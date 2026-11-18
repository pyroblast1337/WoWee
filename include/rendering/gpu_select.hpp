#pragma once

#include "core/env_flag.hpp"

#include <cctype>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace wowee::rendering {

/// A device as far as choosing one is concerned. Not a Vulkan type, so the
/// choice can be tested without a GPU.
struct GpuInfo {
    std::string name;
    uint32_t vendorId = 0;
    uint32_t deviceId = 0;
};

/// `vendor:device` in hex, as `10de:2486`: the form MESA_VK_DEVICE_SELECT takes,
/// and the one the log prints, so an ID can be pasted from the log into WOWEE_GPU.
[[nodiscard]] inline std::string gpuIdString(uint32_t vendorId, uint32_t deviceId) {
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%04x:%04x", static_cast<unsigned>(vendorId),
                  static_cast<unsigned>(deviceId));
    return buf;
}

/// `NVIDIA GeForce RTX 3060 Ti (10de:2486)`
[[nodiscard]] inline std::string describeGpu(const GpuInfo& gpu) {
    return gpu.name + " (" + gpuIdString(gpu.vendorId, gpu.deviceId) + ")";
}

[[nodiscard]] inline std::string describeGpus(const std::vector<GpuInfo>& gpus) {
    std::string out;
    for (const GpuInfo& gpu : gpus) {
        if (!out.empty()) out += ", ";
        out += describeGpu(gpu);
    }
    return out;
}

/// The kinds of device that ranking tells apart.
enum class GpuKind {
    Discrete,  ///< a GPU of its own
    OtherGpu,  ///< integrated, virtual, or of no stated type
    Cpu,       ///< Vulkan drawn in software: lavapipe, SwiftShader
};

/// How strongly to prefer a device, the higher the better. In order of weight:
///  - any GPU over Vulkan on the CPU, whatever version each reports;
///  - a device that reports the Vulkan version the client is written for over
///    one that does not, as only it has what the client takes from that
///    version (synchronization2, dynamic rendering);
///  - a discrete GPU over any other.
[[nodiscard]] constexpr int gpuRank(GpuKind kind, bool hasWantedApiVersion) {
    return (kind != GpuKind::Cpu ? 4 : 0) + (hasWantedApiVersion ? 2 : 0) +
           (kind == GpuKind::Discrete ? 1 : 0);
}

namespace gpu_select_detail {

inline std::string_view trim(std::string_view s) {
    const auto space = [](char c) { return std::isspace(static_cast<unsigned char>(c)) != 0; };
    while (!s.empty() && space(s.front())) s.remove_prefix(1);
    while (!s.empty() && space(s.back())) s.remove_suffix(1);
    return s;
}

inline int hexDigit(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

/// Optional `0x`, then 1 to 8 hex digits. Not strtoul, which also takes signs
/// and blanks.
inline std::optional<uint32_t> parseHexId(std::string_view s) {
    if (s.size() >= 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) s.remove_prefix(2);
    if (s.empty() || s.size() > 8) return std::nullopt;
    uint32_t value = 0;
    for (const char c : s) {
        const int digit = hexDigit(c);
        if (digit < 0) return std::nullopt;
        value = (value << 4) | static_cast<uint32_t>(digit);
    }
    return value;
}

/// WOWEE_GPU without its blanks and one trailing `!`, as MESA_VK_DEVICE_SELECT
/// writes it.
inline std::string_view unmarked(std::string_view want) {
    want = trim(want);
    if (!want.empty() && want.back() == '!') want = trim(want.substr(0, want.size() - 1));
    return want;
}

/// One of the ways every WOWEE_* switch is turned off: `0`, `off`, `false` or
/// `no`, in any case. Not part of a name, though `0` is in many.
inline bool isOff(std::string_view want) {
    return !want.empty() && !core::envValueEnables(std::string(want), true);
}

/// The ID out of a device as the log prints it, `name (vendor:device)`, or
/// `want` as it was if it is not one. The last brackets have to close the
/// value and hold its only colon, so two entries pasted together are not
/// taken for the second of them.
inline std::string_view idInLogEntry(std::string_view want) {
    if (want.empty() || want.back() != ')') return want;
    const size_t open = want.rfind('(');
    const size_t colon = want.find(':');
    if (open == std::string_view::npos || colon == std::string_view::npos || colon < open ||
        want.find(':', colon + 1) != std::string_view::npos) {
        return want;
    }
    return trim(want.substr(open + 1, want.size() - open - 2));
}

}  // namespace gpu_select_detail

/// True if `want`, the value of WOWEE_GPU, is the ID of `gpu`. WOWEE_GPU
/// takes a device's `vendor:device` ID and nothing else:
///  - the ID in hex, as the log prints it (`10de:2486`; `0x` optional, any
///    case);
///  - or a device pasted whole from the log, `name (vendor:device)`, which is
///    read by its ID alone.
/// Names are not matched, so a value that is not an ID names no device: a
/// name or part of one (`nvidia`), and a bare number (`10de`, `1050`), as
/// there is no vendor-only form. Blanks and one trailing `!` (as in
/// MESA_VK_DEVICE_SELECT) are ignored, and the values that turn a WOWEE_*
/// switch off (`0`, `off`, `false`, `no`) name no device either.
[[nodiscard]] inline bool matchesGpuOverride(const GpuInfo& gpu, std::string_view want) {
    using namespace gpu_select_detail;

    want = unmarked(want);
    if (want.empty() || isOff(want)) return false;
    want = idInLogEntry(want);

    const size_t colon = want.find(':');
    if (colon == std::string_view::npos) return false;
    const auto vendorId = parseHexId(want.substr(0, colon));
    const auto deviceId = parseHexId(want.substr(colon + 1));
    return vendorId && deviceId && *vendorId == gpu.vendorId && *deviceId == gpu.deviceId;
}

enum class GpuPickSource {
    Default,          ///< WOWEE_GPU unset, blank, or off (`0`, `off`, `false`, `no`)
    Override,         ///< WOWEE_GPU is the ID of a device
    OverrideNoMatch,  ///< WOWEE_GPU set but not the ID of any: the first is used
};

struct GpuPick {
    size_t index = 0;
    GpuPickSource source = GpuPickSource::Default;
};

/// Index of the device to use. `devices` is best first: with no override, or one
/// that matches nothing, that is the first; an override takes the first match.
/// For an empty `devices` the index is 0 and means nothing.
[[nodiscard]] inline GpuPick pickGpu(const std::vector<GpuInfo>& devices, const char* want) {
    using namespace gpu_select_detail;
    if (want == nullptr || trim(want).empty() || isOff(unmarked(want))) return {};

    for (size_t i = 0; i < devices.size(); ++i) {
        if (matchesGpuOverride(devices[i], want)) return {i, GpuPickSource::Override};
    }
    return {0, GpuPickSource::OverrideNoMatch};
}

/// What the log says about WOWEE_GPU once `pick` is made from `devices`: the
/// device whose ID it is, or that it is the ID of none of them, with their IDs.
/// Both say that WOWEE_GPU takes a vendor:device ID. Empty when WOWEE_GPU was
/// not set, or was set to off.
[[nodiscard]] inline std::string describeGpuOverride(const std::vector<GpuInfo>& devices,
                                                     const GpuPick& pick, const char* want) {
    switch (pick.source) {
        case GpuPickSource::Override:
            return "Vulkan device selected by its vendor:device ID in WOWEE_GPU: " +
                   describeGpu(devices[pick.index]);
        case GpuPickSource::OverrideNoMatch:
            return std::string("WOWEE_GPU=") + (want != nullptr ? want : "") +
                   " is not the vendor:device ID of any available Vulkan device, so the client "
                   "chooses as usual. Available devices, each with its ID: " +
                   describeGpus(devices);
        case GpuPickSource::Default:
            break;
    }
    return {};
}

/// What to tell someone whose start-up failed on `devices[pick.index]`, picked
/// with WOWEE_GPU set to `want` (nullptr if unset): which WOWEE_GPU value
/// tries another of `devices`, or that there is no other.
[[nodiscard]] inline std::string gpuOverrideAdvice(const std::vector<GpuInfo>& devices,
                                                   const GpuPick& pick, const char* want) {
    std::string advice;
    if (pick.source == GpuPickSource::Override && want != nullptr) {
        advice = std::string("It was chosen by WOWEE_GPU=") + want + ". ";
    }

    std::vector<GpuInfo> others;
    for (size_t i = 0; i < devices.size(); ++i) {
        if (i != pick.index) others.push_back(devices[i]);
    }
    if (others.empty()) {
        return advice +
               "It is the only Vulkan device that can draw and present to this window, so "
               "WOWEE_GPU has no other to choose";
    }
    return advice + "To try another device, start with WOWEE_GPU set to its vendor:device ID: " +
           describeGpus(others) + "; for example WOWEE_GPU=" +
           gpuIdString(others.front().vendorId, others.front().deviceId);
}

}  // namespace wowee::rendering
