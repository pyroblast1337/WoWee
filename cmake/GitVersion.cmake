# Writes core/version.hpp: the version the client reports is the last tag
# reachable from HEAD, plus the commit when the tree has uncommitted changes.
#
# Run as a script (cmake -P) from a build-time custom target, not just at configure
# time - otherwise a new tag or commit would not change the binary until someone
# happened to re-run cmake.
#
# Expects: SRC_DIR, IN_FILE, OUT_FILE
#
# Made from `git describe --tags --long --always`, plus "-dirty" when tracked files
# differ from HEAD: "v3.1.56-119-g4ea3aba8-dirty", or only the commit without a tag.
# Not counted as changes:
# - Compiled shaders: the build writes them next to the GLSL, and glslc releases
#   differ in their output, so every build after the first would count as changed,
#   even in a fresh clone.
# - Line endings: Git for Windows checks text files out with CRLF (by default and on
#   GitHub's runners). A git without its settings, such as WSL's or MSYS2's (which
#   CMake finds in an MSYS2 shell), would take them all for changed.
#
# WOWEE_GIT_DESCRIBE in the environment replaces asking git. The container builds
# set it, as they copy the tree without .git and the Linux image has no git:
# container/git-describe.sh or .ps1 work it out on the host in the same way.

set(_describe "$ENV{WOWEE_GIT_DESCRIBE}")
if(_describe STREQUAL "")
    find_package(Git QUIET)
    if(GIT_FOUND)
        # Both print nothing when they fail. safe.directory: the checkout may belong
        # to another user.
        execute_process(
            COMMAND ${GIT_EXECUTABLE} -c safe.directory=* describe --tags --long --always
            WORKING_DIRECTORY ${SRC_DIR}
            OUTPUT_VARIABLE _describe
            OUTPUT_STRIP_TRAILING_WHITESPACE
            ERROR_QUIET
        )
        # --no-optional-locks: this runs on every build, and must not hold the index
        # lock against a git command running beside it.
        # core.autocrlf=input: compare text files as git stores them, with LF.
        execute_process(
            COMMAND ${GIT_EXECUTABLE} -c safe.directory=* -c core.autocrlf=input
                    --no-optional-locks status --porcelain --untracked-files=no
                    -- . ":(exclude)assets/shaders/*.spv"
            WORKING_DIRECTORY ${SRC_DIR}
            OUTPUT_VARIABLE _changes
            ERROR_QUIET
        )
        if(NOT _describe STREQUAL "" AND NOT _changes STREQUAL "")
            string(APPEND _describe "-dirty")
        endif()
    endif()
endif()

# Tag, commits since, commit, changes. Matched from the end: a tag may have dashes
# of its own ("v2.0.3-preview").
set(WOWEE_GIT_VERSION "unknown")
set(WOWEE_GIT_CHANGES "")
if(_describe MATCHES "^(.+)-[0-9]+-g([0-9a-f]+)(-dirty)?$")
    set(WOWEE_GIT_VERSION "${CMAKE_MATCH_1}")
    if(CMAKE_MATCH_3)
        set(WOWEE_GIT_CHANGES "${CMAKE_MATCH_2} with uncommitted changes, ")
    endif()
elseif(_describe MATCHES "^([0-9a-f]+)(-dirty)?$")
    # No tag (shallow clone, fresh fork): the commit is the version.
    set(WOWEE_GIT_VERSION "${CMAKE_MATCH_1}")
    if(CMAKE_MATCH_2)
        set(WOWEE_GIT_CHANGES "with uncommitted changes, ")
    endif()
elseif(NOT _describe STREQUAL "")
    # Anything else in WOWEE_GIT_DESCRIBE, such as a bare tag, is used as it is.
    set(WOWEE_GIT_VERSION "${_describe}")
endif()

# It goes into C++ string literals.
string(REPLACE "\\" "\\\\" WOWEE_GIT_VERSION "${WOWEE_GIT_VERSION}")
string(REPLACE "\"" "\\\"" WOWEE_GIT_VERSION "${WOWEE_GIT_VERSION}")

# Date only, no clock time: a timestamp would differ on every build and force a
# recompile of everything including this header.
string(TIMESTAMP WOWEE_BUILD_DATE "%Y-%m-%d" UTC)

# Leaves the header alone unless the version changed; rewriting it every build
# would rebuild every translation unit that includes it.
configure_file(${IN_FILE} ${OUT_FILE} @ONLY)
