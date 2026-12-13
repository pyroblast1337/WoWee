/// The extractor's progress reporting.
///
/// Extraction is the long stage of a build - minutes on a real game - and the
/// window counted whole stages, so its bar sat still throughout and read as a
/// hang. Options::onProgress is what moves it. This builds a real archive,
/// extracts it, and checks the reports arrive, climb, and finish on the total.
///
/// An archive with its write permission taken away is what a read-only mount
/// or another account's install looks like, and the extractor has to read that
/// too. That case writes its archive byte by byte instead of through StormLib's
/// writer, so unlike the progress case it runs on Linux.

#include <catch_amalgamated.hpp>

#include <StormLib.h>

#include <array>
#include <atomic>
#include <cstdint>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include "tools/asset_extract/extractor.hpp"
#include "tools/asset_extract/path_mapper.hpp"

namespace fs = std::filesystem;

namespace {

/// Enough files that the reporter's own interval is crossed several times;
/// it reports every 128, so this is a handful of updates plus the last one.
constexpr int kFileCount = 400;

fs::path makeScratch(const char* name) {
    const fs::path dir = fs::temp_directory_path() / name;
    std::error_code ec;
    fs::remove_all(dir, ec);
    fs::create_directories(dir, ec);
    return dir;
}

/// A real MPQ, built the way mpq_build builds one. Nothing here is a stand-in:
/// the point is to drive the extractor's own threading, which is what decides
/// whether the reports come out in order.
bool packArchive(const fs::path& from, const fs::path& archivePath) {
    std::error_code ec;
    fs::create_directories(archivePath.parent_path(), ec);
    HANDLE archive = nullptr;
    if (!SFileCreateArchive(archivePath.string().c_str(),
                            MPQ_CREATE_ARCHIVE_V1 | MPQ_CREATE_LISTFILE,
                            kFileCount * 2, &archive)) {
        return false;
    }
    for (const auto& entry : fs::recursive_directory_iterator(from)) {
        if (!entry.is_regular_file()) continue;
        std::string name = fs::relative(entry.path(), from, ec).string();
        for (char& c : name) {
            if (c == '/') c = '\\';
        }
        if (!SFileAddFileEx(archive, entry.path().string().c_str(), name.c_str(),
                            MPQ_FILE_REPLACEEXISTING | MPQ_FILE_COMPRESS,
                            MPQ_COMPRESSION_ZLIB, MPQ_COMPRESSION_NEXT_SAME)) {
            SFileCloseArchive(archive);
            return false;
        }
    }
    SFileCloseArchive(archive);
    return true;
}

/// The 0x500 words MPQ's name hashing and table encryption draw on, built the
/// way StormLib builds them.
const std::array<std::uint32_t, 0x500>& mpqCryptTable() {
    static const std::array<std::uint32_t, 0x500> table = [] {
        std::array<std::uint32_t, 0x500> words{};
        std::uint32_t seed = 0x00100001;
        for (std::uint32_t i = 0; i < 0x100; ++i) {
            for (std::uint32_t j = i; j < 0x500; j += 0x100) {
                seed = (seed * 125 + 3) % 0x2AAAAB;
                const std::uint32_t high = (seed & 0xFFFF) << 16;
                seed = (seed * 125 + 3) % 0x2AAAAB;
                words[j] = high | (seed & 0xFFFF);
            }
        }
        return words;
    }();
    return table;
}

// Which hash of a name: its hash table slot, the two halves of the name the
// slot stores, and an encryption key.
constexpr std::uint32_t kHashSlot = 0x000;
constexpr std::uint32_t kHashNameA = 0x100;
constexpr std::uint32_t kHashNameB = 0x200;
constexpr std::uint32_t kHashKey = 0x300;

std::uint32_t mpqHash(const std::string& name, std::uint32_t kind) {
    std::uint32_t seed1 = 0x7FED7FED;
    std::uint32_t seed2 = 0xEEEEEEEE;
    for (const unsigned char c : name) {
        // Case-blind, and either slash: as StormLib hashes a name.
        std::uint32_t ch = c;
        if (ch >= 'a' && ch <= 'z') ch -= 'a' - 'A';
        if (ch == '/') ch = '\\';
        seed1 = mpqCryptTable()[kind + ch] ^ (seed1 + seed2);
        seed2 = ch + seed1 + seed2 + (seed2 << 5) + 3;
    }
    return seed1;
}

void mpqEncrypt(std::vector<std::uint32_t>& words, std::uint32_t key) {
    std::uint32_t seed = 0xEEEEEEEE;
    for (std::uint32_t& word : words) {
        seed += mpqCryptTable()[0x400 + (key & 0xFF)];
        const std::uint32_t plain = word;
        word = plain ^ (key + seed);
        key = ((~key << 0x15) + 0x11111111) | (key >> 0x0B);
        seed = plain + seed + (seed << 5) + 3;
    }
}

/// A version 1 MPQ written byte by byte: each file stored as it is, a
/// (listfile) naming them, and the hash and block tables encrypted as in any
/// MPQ. It needs nothing of StormLib's writer, the part of Debian's and
/// Ubuntu's StormLib that aborts.
bool writeArchiveByHand(const fs::path& path,
                        const std::vector<std::pair<std::string, std::string>>& files) {
    std::vector<std::pair<std::string, std::string>> entries = files;
    std::string listfile;
    for (const auto& file : files) listfile += file.first + "\r\n";
    entries.emplace_back("(listfile)", listfile);

    constexpr std::uint32_t kHeaderSize = 32;
    constexpr std::uint32_t kSlots = 16;  // a power of two, more than there are files

    // The files follow the header; each block entry is offset, stored size, size, flags.
    std::string body;
    std::vector<std::uint32_t> blocks;
    for (const auto& entry : entries) {
        const auto size = static_cast<std::uint32_t>(entry.second.size());
        blocks.insert(blocks.end(), {kHeaderSize + static_cast<std::uint32_t>(body.size()),
                                     size, size, MPQ_FILE_EXISTS});
        body += entry.second;
    }

    // Each slot is the name's two hashes, its locale and platform (0, neutral)
    // and its block. An unused slot is all ones.
    std::vector<std::uint32_t> slots(kSlots * 4, HASH_ENTRY_FREE);
    for (std::uint32_t block = 0; block < entries.size(); ++block) {
        const std::string& name = entries[block].first;
        std::uint32_t slot = mpqHash(name, kHashSlot) % kSlots;
        while (slots[slot * 4 + 3] != HASH_ENTRY_FREE) slot = (slot + 1) % kSlots;
        slots[slot * 4 + 0] = mpqHash(name, kHashNameA);
        slots[slot * 4 + 1] = mpqHash(name, kHashNameB);
        slots[slot * 4 + 2] = 0;
        slots[slot * 4 + 3] = block;
    }
    mpqEncrypt(slots, MPQ_KEY_HASH_TABLE);
    mpqEncrypt(blocks, MPQ_KEY_BLOCK_TABLE);

    const auto hashTablePos = kHeaderSize + static_cast<std::uint32_t>(body.size());
    const auto blockTablePos = hashTablePos + static_cast<std::uint32_t>(slots.size() * 4);
    const auto archiveSize = blockTablePos + static_cast<std::uint32_t>(blocks.size() * 4);
    const std::vector<std::uint32_t> header = {
        ID_MPQ, kHeaderSize, archiveSize,
        3u << 16,  // format version 0, and sectors of 512 << 3 bytes
        hashTablePos, blockTablePos, kSlots, static_cast<std::uint32_t>(entries.size())};

    std::error_code ec;
    fs::create_directories(path.parent_path(), ec);
    std::ofstream out(path, std::ios::binary);
    const auto put = [&out](const std::vector<std::uint32_t>& words) {
        for (const std::uint32_t word : words) {
            const char bytes[4] = {static_cast<char>(word), static_cast<char>(word >> 8),
                                   static_cast<char>(word >> 16), static_cast<char>(word >> 24)};
            out.write(bytes, 4);
        }
    };
    put(header);
    out.write(body.data(), static_cast<std::streamsize>(body.size()));
    put(slots);
    put(blocks);
    return static_cast<bool>(out);
}

}  // namespace

TEST_CASE("extraction reports progress as it goes", "[extract][progress]") {
#ifdef __linux__
    // Debian and Ubuntu package StormLib 9.22 built against a libtomcrypt
    // whose hash_state is larger than the buffer StormLib reserves for it,
    // so its *writer* aborts on an internal assertion:
    //
    //   SFileAddFile.cpp:103: Assertion `sizeof(hf->hctx) >= sizeof(hash_state)`
    //
    // It aborts rather than failing, so there is nothing to catch. Only the
    // writer is affected and this client never writes an archive - the
    // extractor reads - so what is lost here is the fixture, not coverage of
    // the thing under test. The reading half runs everywhere else.
    SKIP("Ubuntu's StormLib build asserts when creating an archive");
#endif
    const fs::path root = makeScratch("wowee_extract_progress");
    const fs::path src = root / "src";
    std::error_code ec;
    fs::create_directories(src / "World" / "Maps", ec);

    for (int i = 0; i < kFileCount; ++i) {
        std::ofstream out(src / "World" / "Maps" / ("tile" + std::to_string(i) + ".wdt"),
                          std::ios::binary);
        out << "tile " << i << " contents";
    }

    const fs::path data = root / "game" / "Data";
    REQUIRE(packArchive(src, data / "lichking.MPQ"));

    // What the callback saw, in the order it saw it.
    std::mutex mutex;
    std::vector<std::pair<std::size_t, std::size_t>> reports;

    wowee::tools::Extractor::Options opts;
    opts.mpqDir = data.string();
    opts.outputDir = (root / "out").string();
    opts.expansion = "wotlk";
    opts.onProgress = [&](std::size_t done, std::size_t total) {
        std::lock_guard<std::mutex> lock(mutex);
        reports.emplace_back(done, total);
    };

    REQUIRE(wowee::tools::Extractor::run(opts));

    std::lock_guard<std::mutex> lock(mutex);

    // It said something at all. Before onProgress existed the only sign of
    // life during this stage was a line of stdout nothing displays.
    REQUIRE_FALSE(reports.empty());

    // More than once, so a bar has something to animate rather than one jump
    // at the end that is indistinguishable from no reporting.
    CHECK(reports.size() > 1);

    for (const auto& [done, total] : reports) {
        CHECK(total == static_cast<std::size_t>(kFileCount));
        CHECK(done <= total);
    }

    // And it arrives at the end. The reporter counts in steps of 128, so
    // without a final report a bar stops a little short of full and stays
    // there - which reads as a build that did not finish.
    CHECK(reports.back().first == static_cast<std::size_t>(kFileCount));

    fs::remove_all(root, ec);
}

TEST_CASE("extraction reads an archive it may not write", "[extract]") {
    // StormLib's two table keys are hashes of the tables' names, so getting them
    // back checks the hashing every name in the archive below goes through.
    REQUIRE(mpqHash("(hash table)", kHashKey) == MPQ_KEY_HASH_TABLE);
    REQUIRE(mpqHash("(block table)", kHashKey) == MPQ_KEY_BLOCK_TABLE);

    const fs::path root = makeScratch("wowee_extract_read_only");
    const fs::path data = root / "game" / "Data";
    const fs::path archive = data / "lichking.MPQ";
    REQUIRE(writeArchiveByHand(archive, {{"World\\Maps\\tile.wdt", "tile contents"}}));

    // Opened with no flags, StormLib asks for write access as well, and an
    // archive like this one failed to open - so there was nothing to extract.
    fs::permissions(archive,
                    fs::perms::owner_write | fs::perms::group_write | fs::perms::others_write,
                    fs::perm_options::remove);

    // Root opens it for writing all the same, and so would StormLib, so the case
    // would pass with or without the fix.
    std::error_code ec;
    if (std::ofstream(archive, std::ios::binary | std::ios::app).is_open()) {
        fs::remove_all(root, ec);
        SKIP("a file without write permission still opens for writing (running as root?)");
    }

    wowee::tools::Extractor::Options opts;
    opts.mpqDir = data.string();
    opts.outputDir = (root / "out").string();
    opts.expansion = "wotlk";
    const bool extracted = wowee::tools::Extractor::run(opts);

    // Writable again before anything can fail: DeleteFile refuses a read-only
    // file on Windows, and the next run starts by deleting this one.
    fs::permissions(archive, fs::perms::owner_write, fs::perm_options::add, ec);

    REQUIRE(extracted);

    // And what came out is what went in, read through the read-only handle.
    std::ifstream in(root / "out" / wowee::tools::PathMapper::mapPath("World\\Maps\\tile.wdt"),
                     std::ios::binary);
    const std::string contents{std::istreambuf_iterator<char>(in),
                               std::istreambuf_iterator<char>()};
    CHECK(contents == "tile contents");

    in.close();
    fs::remove_all(root, ec);
}
