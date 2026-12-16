# Verify the archive produced by CPack: extract it, check MANIFEST.txt hashes,
# and run the shipped portable check.sh from a relocation-friendly temp dir.
if(NOT DEFINED PACKAGE_GLOB)
    message(FATAL_ERROR "PACKAGE_GLOB is required")
endif()
if(NOT DEFINED VERIFY_TEMP_DIR)
    set(VERIFY_TEMP_DIR "${CMAKE_BINARY_DIR}/tmp/package-check")
endif()
file(GLOB _packages "${PACKAGE_GLOB}")
if(NOT _packages)
    message(FATAL_ERROR "No package matches ${PACKAGE_GLOB}")
endif()
list(SORT _packages)
list(GET _packages -1 _package)
file(SIZE "${_package}" _package_size)
file(SHA256 "${_package}" _package_hash)
file(REMOVE_RECURSE "${VERIFY_TEMP_DIR}")
file(MAKE_DIRECTORY "${VERIFY_TEMP_DIR}")
file(ARCHIVE_EXTRACT INPUT "${_package}" DESTINATION "${VERIFY_TEMP_DIR}")
set(_root "${VERIFY_TEMP_DIR}/onetri")
if(NOT EXISTS "${_root}/MANIFEST.txt")
    message(FATAL_ERROR "Extracted package has no onetri/MANIFEST.txt")
endif()

set(_count 0)
file(STRINGS "${_root}/MANIFEST.txt" _lines)
foreach(_line IN LISTS _lines)
    if(_line MATCHES "^#" OR _line STREQUAL "")
        continue()
    endif()
    string(REGEX MATCH "^([0-9a-f]+)  +([0-9]+)  (.+)$" _m "${_line}")
    if(NOT _m)
        message(FATAL_ERROR "Malformed MANIFEST line: ${_line}")
    endif()
    set(_digest "${CMAKE_MATCH_1}")
    set(_size "${CMAKE_MATCH_2}")
    set(_rel "${CMAKE_MATCH_3}")
    set(_full "${_root}/${_rel}")
    if(NOT EXISTS "${_full}")
        message(FATAL_ERROR "Package is missing ${_rel}")
    endif()
    file(SHA256 "${_full}" _got_digest)
    file(SIZE "${_full}" _got_size)
    if(NOT _got_digest STREQUAL _digest OR NOT _got_size EQUAL _size)
        message(FATAL_ERROR "Package hash/size mismatch: ${_rel}")
    endif()
    math(EXPR _count "${_count} + 1")
endforeach()

# The package is an allowlist, not a copy of the SDK.  Only native module
# directories used by the trusted/sandbox profiles may be present, and no
# runtime caches or model/test artefacts may leak into the archive.
set(_allowed_modules
    dasAudio dasGlfw dasGlsl dasOpenGL dasStbImage dasHV dasOPENAI)
file(GLOB _module_entries LIST_DIRECTORIES true "${_root}/modules/*")
foreach(_entry IN LISTS _module_entries)
    if(IS_DIRECTORY "${_entry}")
        get_filename_component(_name "${_entry}" NAME)
        list(FIND _allowed_modules "${_name}" _allowed_at)
        if(_allowed_at LESS 0)
            message(FATAL_ERROR "Package contains non-allowlisted module: ${_name}")
        endif()
    endif()
endforeach()
file(GLOB_RECURSE _forbidden_files
    "${_root}/*imgui*" "${_root}/*ImGui*"
    "${_root}/*.dascache" "${_root}/*.das_module.manifest"
    "${_root}/.cache/*"
    "${_root}/chat/escape.das"
    "${_root}/chat/tests/assistant_probe_tmp.das"
    "${_root}/scripts/chat_selftest_tmp/*"
    "${_root}/scripts/sandbox_check_tmp/*"
    "${_root}/games/sandbox_check_tmp/*")
if(_forbidden_files)
    message(FATAL_ERROR "Package contains forbidden files: ${_forbidden_files}")
endif()

file(CHMOD "${_root}/check.sh" "${_root}/run.sh" "${_root}/chat.sh"
    PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE
                GROUP_READ GROUP_EXECUTE WORLD_READ WORLD_EXECUTE)
foreach(_exe bin/onetri bin/daslang)
    if(EXISTS "${_root}/${_exe}")
        file(CHMOD "${_root}/${_exe}"
            PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE
                        GROUP_READ GROUP_EXECUTE WORLD_READ WORLD_EXECUTE)
    endif()
endforeach()
# A host package must not carry the unrestricted stock SDK launcher under
# the conventional bin/daslang name.  It is a copy of the sandboxed host, so
# assistant/developer invocations cannot bypass the path-based policy.
if(EXISTS "${_root}/bin/onetri" OR EXISTS "${_root}/bin/onetri.exe")
    set(_host_bin "${_root}/bin/onetri")
    set(_compat_bin "${_root}/bin/daslang")
    if(EXISTS "${_root}/bin/onetri.exe")
        set(_host_bin "${_root}/bin/onetri.exe")
        set(_compat_bin "${_root}/bin/daslang.exe")
    endif()
    if(NOT EXISTS "${_compat_bin}")
        message(FATAL_ERROR "Package has no sandboxed bin/daslang compatibility launcher")
    endif()
    file(SHA256 "${_host_bin}" _host_digest)
    file(SHA256 "${_compat_bin}" _compat_digest)
    if(NOT _host_digest STREQUAL _compat_digest)
        message(FATAL_ERROR "Package bin/daslang is not the sandboxed host alias")
    endif()
endif()
if(WIN32)
    # The shell launcher is a Unix convenience; run the same four checks
    # through the packaged CMake script on Windows.
    set(CHECK_STAGE "${_root}")
    set(CHECK_NAME "packaged_engine_selftest")
    set(CHECK_COMMAND "${_root}/bin/onetri.exe" "--" "-selftest")
    set(CHECK_EXPECT "SELFTEST RESULT OK")
    include("${_root}/cmake/RunCheck.cmake")
    set(CHECK_NAME "packaged_maze_selftest")
    set(CHECK_COMMAND "${_root}/bin/onetri.exe" "-script" "maze/app.das" "--" "-selftest")
    set(CHECK_EXPECT "MZTEST RESULT OK")
    include("${_root}/cmake/RunCheck.cmake")
    set(CHECK_NAME "packaged_engine_golden")
    set(CHECK_COMMAND "${_root}/bin/onetri.exe" "--" "-backend" "null"
        "-max-frames" "1000" "-click-frame" "30,60"
        "-mouse-x" "1279" "-mouse-y" "400")
    set(CHECK_EXPECT "POLYCHECK tris 1000 frames 1000"
        "STATE gs=5 score=0 lives=3 kills=0 wave=1 grazes=0 bullets=3 enemies=4")
    include("${_root}/cmake/RunCheck.cmake")
    set(CHECK_NAME "packaged_maze_golden")
    set(CHECK_COMMAND "${_root}/bin/onetri.exe" "-script" "maze/app.das" "--"
        "-backend" "null" "-auto-solve" "-seed" "7" "-max-frames" "9000")
    set(CHECK_EXPECT "POLYCHECK tris 7177 frames 7177"
        "STATE px=2.1 py=4.5 yaw=6.2 won=1 time=79.0 frames=7177 seed=7")
    include("${_root}/cmake/RunCheck.cmake")
    set(CHECK_NAME "packaged_chat_selftest")
    set(CHECK_COMMAND "${_root}/bin/onetri.exe" "-script" "chat/app.das" "--" "-selftest")
    set(CHECK_EXPECT "CHAT SELFTEST RESULT OK")
    include("${_root}/cmake/RunCheck.cmake")
else()
    execute_process(
        COMMAND "${_root}/check.sh"
        WORKING_DIRECTORY "${VERIFY_TEMP_DIR}"
        RESULT_VARIABLE _rc
        OUTPUT_VARIABLE _out
        ERROR_VARIABLE _err
        TIMEOUT 900)
    set(_text "${_out}\n${_err}")
    if(NOT _rc EQUAL 0)
        message(FATAL_ERROR "Packaged check.sh failed (${_rc})\n${_text}")
    endif()
    string(FIND "${_text}" "ONETRI PORTABLE CHECK OK" _ok)
    if(_ok LESS 0)
        message(FATAL_ERROR "Packaged check.sh did not report success\n${_text}")
    endif()
endif()

# Re-run the adversarial runtime checks against the relocated package, not
# only against the build-tree stage.  This proves that the archive itself
# carries the same sandbox boundary.
set(CHECK_STAGE "${_root}")
set(CHECK_HOST "${_root}/bin/onetri${CMAKE_EXECUTABLE_SUFFIX}")
include("${_root}/cmake/SandboxCheck.cmake")

message(STATUS "Package: ${_package}")
message(STATUS "Size:    ${_package_size} bytes")
message(STATUS "SHA256:  ${_package_hash}")
message(STATUS "Manifest: ${_count} files verified")
message(STATUS "Relocated check.sh: PASS")
