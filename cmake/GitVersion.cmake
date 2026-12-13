# Writes core/version.hpp: the version the client reports is the last tag
# reachable from HEAD, and a build from a tree with uncommitted changes names the
# commit they were made on as well.
#
# Run as a script (cmake -P) from a build-time custom target, not just at configure
# time - otherwise tagging a release, or committing, would not change the binary
# until someone happened to re-run cmake.
#
# Expects: SRC_DIR, IN_FILE, OUT_FILE
#
# It goes by `git describe --tags --long --always`, with "-dirty" on the end when
# tracked files differ from HEAD: "v3.1.56-119-g4ea3aba8-dirty", or only the
# commit when there is no tag to go by. The SPIR-V the build compiles next to the
# GLSL does not count as a change: it is the build's own output, and glslc
# releases do not write it byte for byte alike, so counting it would mark every
# build after the first, a fresh clone's included. Nor do line endings count: Git
# for Windows, as installed by default and on GitHub's runners, checks text files
# out with CRLF, and another git reading that checkout without its settings -
# MSYS2's, which CMake finds in an MSYS2 shell, or WSL's - would take every one of
# them for changed. Where there is no git to ask - the container builds copy the
# tree without .git, and the Linux image has no git at all - the same is given in
# the environment variable WOWEE_GIT_DESCRIBE, which container/git-describe.sh or
# .ps1 work out on the host in the same way.

set(_describe "$ENV{WOWEE_GIT_DESCRIBE}")
if(_describe STREQUAL "")
    find_package(Git QUIET)
    if(GIT_FOUND)
        execute_process(
            COMMAND ${GIT_EXECUTABLE} describe --tags --long --always
            WORKING_DIRECTORY ${SRC_DIR}
            OUTPUT_VARIABLE _describe
            OUTPUT_STRIP_TRAILING_WHITESPACE
            ERROR_QUIET
            RESULT_VARIABLE _describe_result
        )
        if(NOT _describe_result EQUAL 0)
            set(_describe "")
        elseif(NOT _describe STREQUAL "")
            # --no-optional-locks: this runs on every build, and must not hold
            # the index lock against whatever git command is running beside it.
            # core.autocrlf=input: compare text files as git would store them,
            # with CRLF turned into LF, so line endings do not count (see above).
            execute_process(
                COMMAND ${GIT_EXECUTABLE} -c core.autocrlf=input --no-optional-locks
                        status --porcelain --untracked-files=no
                        -- . ":(exclude)assets/shaders/*.spv"
                WORKING_DIRECTORY ${SRC_DIR}
                OUTPUT_VARIABLE _changes
                ERROR_QUIET
                RESULT_VARIABLE _status_result
            )
            if(_status_result EQUAL 0 AND NOT _changes STREQUAL "")
                string(APPEND _describe "-dirty")
            endif()
        endif()
    endif()
endif()

# The tag, the count of commits since, the commit, and whether there were
# changes on top of it. Matched from the end: a tag may have dashes of its own,
# as "v2.0.3-preview" does.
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
    # Anything else in WOWEE_GIT_DESCRIBE, such as a bare tag, is the version.
    set(WOWEE_GIT_VERSION "${_describe}")
endif()

# Both go into C++ string literals.
foreach(_var IN ITEMS WOWEE_GIT_VERSION WOWEE_GIT_CHANGES)
    string(REPLACE "\\" "\\\\" ${_var} "${${_var}}")
    string(REPLACE "\"" "\\\"" ${_var} "${${_var}}")
endforeach()

# Date only, no clock time: a timestamp would differ on every build and force a
# recompile of everything including this header.
string(TIMESTAMP WOWEE_BUILD_DATE "%Y-%m-%d" UTC)

configure_file(${IN_FILE} ${OUT_FILE}.tmp @ONLY)

# Only touch the real header when the version actually changed; rewriting it every
# build would rebuild every translation unit that includes it.
execute_process(
    COMMAND ${CMAKE_COMMAND} -E copy_if_different ${OUT_FILE}.tmp ${OUT_FILE}
)
file(REMOVE ${OUT_FILE}.tmp)
