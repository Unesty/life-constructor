cmake_minimum_required(VERSION 3.21)

# OneTri portable build.
#
# The game itself is plain-text daslang source; the only compiled project
# artifact is the small engine host.  The official daslang SDK supplies the
# interpreter runtime, native modules and script libraries.  Nothing in this
# file depends on a particular checkout path, temp directory, display server,
# browser, Node installation or LLVM package.
project(OneTri VERSION 1.0.0 LANGUAGES NONE)

include(GNUInstallDirs)
include(CMakeParseArguments)

# ---------------------------------------------------------------------------
# User-facing parameters
# ---------------------------------------------------------------------------
option(ONETRI_BUILD_HOST "Build the compiled onetri engine host" ON)
option(ONETRI_STAGE_RUNTIME "Stage the daslang runtime into the build tree" ON)
option(ONETRI_BUILD_TESTS "Register portable CTest checks" ON)
option(ONETRI_ENABLE_VM_TESTS
       "Also register the VM-only Xvfb/llvmpipe/Node/browser regression stand" OFF)
option(ONETRI_DOWNLOAD_DASLANG
       "Download the official daslang SDK when ONETRI_DASLANG_SDK_DIR is not set" ON)

set(ONETRI_DASLANG_VERSION "0.6.5" CACHE STRING
    "Official daslang SDK version used for automatic downloads")
set(ONETRI_DASLANG_SDK_DIR "" CACHE PATH
    "Extracted official daslang SDK/bundle (bin/, lib/, include/, daslib/, modules/). \
May also be supplied with the DASLANG_ROOT environment variable")
set(ONETRI_DASLANG_CONTENT_DIR "" CACHE PATH
    "Curated daslib/modules/skills tree to ship. Defaults to <source>/sdk when present, \
otherwise to ONETRI_DASLANG_SDK_DIR")
set(ONETRI_DASLANG_INCLUDE_DIR "" CACHE PATH
    "Override for the daslang C++ headers (default: <SDK>/include)")
set(ONETRI_DASLANG_LIBRARY_DIR "" CACHE PATH
    "Override for the daslang runtime/linker libraries (default: <SDK>/lib)")
set(ONETRI_DASLANG_BUNDLE_URL "" CACHE STRING
    "Override URL for the official SDK archive (any platform)")
set(ONETRI_DASLANG_BUNDLE_SHA256 "" CACHE STRING
    "Optional SHA-256 of ONETRI_DASLANG_BUNDLE_URL")

set(ONETRI_STAGE_DIR "${CMAKE_BINARY_DIR}/stage/onetri" CACHE PATH
    "Out-of-tree runnable package staging directory")
set(ONETRI_TEMP_DIR "${CMAKE_BINARY_DIR}/tmp" CACHE PATH
    "Scratch directory used by packaging checks")
set(ONETRI_DOWNLOAD_DIR "${CMAKE_BINARY_DIR}/_downloads" CACHE PATH
    "Cache for automatically downloaded SDK archives")
set(ONETRI_RUNTIME_BINDIR "bin" CACHE STRING
    "Runtime executable directory inside the stage/install tree")
set(ONETRI_RUNTIME_LIBDIR "lib" CACHE STRING
    "Runtime shared-library directory inside the stage/install tree")
# Build-time module allowlist.  Only the native modules used by the trusted
# engine/chat profiles are staged; the sandbox profiles get a strict subset.
# This is deliberately not the whole SDK: a cached older build or a future
# SDK cannot make LLVM, live-host, clipboard or ImGui part of the package.
set(ONETRI_DASLANG_MODULES
    "dasAudio;dasGlfw;dasGlsl;dasOpenGL;dasStbImage;dasHV;dasOPENAI"
    CACHE STRING "Native module directories copied from the content tree (allowlist)" FORCE)
list(REMOVE_ITEM ONETRI_DASLANG_MODULES "dasImgui")

if(ONETRI_RUNTIME_BINDIR STREQUAL "" OR ONETRI_RUNTIME_LIBDIR STREQUAL "")
    message(FATAL_ERROR "ONETRI_RUNTIME_BINDIR and ONETRI_RUNTIME_LIBDIR must not be empty")
endif()
if(IS_ABSOLUTE "${ONETRI_RUNTIME_BINDIR}" OR IS_ABSOLUTE "${ONETRI_RUNTIME_LIBDIR}")
    message(FATAL_ERROR "Runtime bin/lib directories must be relative to the stage root")
endif()
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
    set(CMAKE_INSTALL_PREFIX "${CMAKE_BINARY_DIR}/install" CACHE PATH
        "Install prefix (defaults to the build tree, never the source tree)" FORCE)
endif()
get_filename_component(_stage_abs "${ONETRI_STAGE_DIR}" ABSOLUTE)
get_filename_component(_prefix_abs "${CMAKE_INSTALL_PREFIX}" ABSOLUTE)
if(_stage_abs STREQUAL _prefix_abs)
    message(FATAL_ERROR "ONETRI_STAGE_DIR and CMAKE_INSTALL_PREFIX must differ")
endif()
foreach(_path_var ONETRI_STAGE_DIR ONETRI_TEMP_DIR ONETRI_DOWNLOAD_DIR)
    get_filename_component(_path_abs "${${_path_var}}" ABSOLUTE)
    set(${_path_var} "${_path_abs}")
    set(${_path_var} "${_path_abs}" CACHE PATH "" FORCE)
endforeach()
file(MAKE_DIRECTORY "${ONETRI_TEMP_DIR}" "${ONETRI_DOWNLOAD_DIR}")

# ---------------------------------------------------------------------------
# Locate or fetch the official daslang SDK
# ---------------------------------------------------------------------------
if(ONETRI_DASLANG_SDK_DIR STREQUAL "" AND DEFINED ENV{DASLANG_ROOT})
    set(ONETRI_DASLANG_SDK_DIR "$ENV{DASLANG_ROOT}")
endif()
if(ONETRI_DASLANG_SDK_DIR STREQUAL "" AND ONETRI_DOWNLOAD_DASLANG)
    include("${CMAKE_CURRENT_SOURCE_DIR}/cmake/DownloadDaslang.cmake")
endif()
if(ONETRI_DASLANG_SDK_DIR STREQUAL "")
    message(FATAL_ERROR
        "No daslang SDK. Set -DONETRI_DASLANG_SDK_DIR=/path/to/daslang-bundle "
        "(or DASLANG_ROOT), or leave ONETRI_DOWNLOAD_DASLANG=ON on a supported "
        "platform. The SDK must contain bin/, lib/, daslib/ and modules/.")
endif()
get_filename_component(ONETRI_DASLANG_SDK_DIR "${ONETRI_DASLANG_SDK_DIR}" ABSOLUTE)
if(NOT EXISTS "${ONETRI_DASLANG_SDK_DIR}")
    message(FATAL_ERROR "ONETRI_DASLANG_SDK_DIR does not exist: ${ONETRI_DASLANG_SDK_DIR}")
endif()

if(ONETRI_DASLANG_CONTENT_DIR STREQUAL "")
    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/sdk/daslib"
       AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/sdk/modules")
        set(ONETRI_DASLANG_CONTENT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/sdk")
    else()
        set(ONETRI_DASLANG_CONTENT_DIR "${ONETRI_DASLANG_SDK_DIR}")
    endif()
endif()
get_filename_component(ONETRI_DASLANG_CONTENT_DIR "${ONETRI_DASLANG_CONTENT_DIR}" ABSOLUTE)

set(_das_bin_dir "${ONETRI_DASLANG_SDK_DIR}/bin")
set(_das_lib_dir "${ONETRI_DASLANG_SDK_DIR}/lib")
if(NOT ONETRI_DASLANG_LIBRARY_DIR STREQUAL "")
    set(_das_lib_dir "${ONETRI_DASLANG_LIBRARY_DIR}")
endif()
if(NOT ONETRI_DASLANG_INCLUDE_DIR STREQUAL "")
    set(_das_include_dir "${ONETRI_DASLANG_INCLUDE_DIR}")
else()
    set(_das_include_dir "${ONETRI_DASLANG_SDK_DIR}/include")
endif()

find_program(ONETRI_DASLANG_EXECUTABLE
    NAMES daslang daslang.exe
    HINTS "${_das_bin_dir}"
    NO_DEFAULT_PATH)
if(NOT ONETRI_DASLANG_EXECUTABLE)
    message(FATAL_ERROR "daslang executable not found under ${_das_bin_dir}")
endif()

# The official Linux bundle calls these liblibDaScriptDyn*.so; CMake's normal
# `lib` prefix lookup turns the names below into the right files.  The runtime
# list itself is copied verbatim, preserving the upstream names.
find_library(ONETRI_DAS_DYN_LIBRARY
    NAMES libDaScriptDyn
    HINTS "${_das_lib_dir}" NO_DEFAULT_PATH)
find_library(ONETRI_DAS_DYN_RUNTIME_LIBRARY
    NAMES libDaScriptDyn_runtime
    HINTS "${_das_lib_dir}" NO_DEFAULT_PATH)

set(ONETRI_RUNTIME_BIN_FILES "")
set(ONETRI_RUNTIME_LIB_FILES "")
if(ONETRI_STAGE_RUNTIME)
    list(APPEND ONETRI_RUNTIME_BIN_FILES "${ONETRI_DASLANG_EXECUTABLE}")
    if(WIN32)
        file(GLOB _runtime_bin_dlls "${_das_bin_dir}/*.dll")
        file(GLOB _runtime_lib_dlls "${_das_lib_dir}/*.dll")
        list(APPEND ONETRI_RUNTIME_BIN_FILES ${_runtime_bin_dlls})
        list(APPEND ONETRI_RUNTIME_LIB_FILES ${_runtime_lib_dlls})
        # Import-library based SDK layouts keep the runtime DLL beside the
        # executable; copy any DLL found in lib/ to both locations below.
        foreach(_dll IN LISTS _runtime_lib_dlls)
            get_filename_component(_dll_name "${_dll}" NAME)
            list(APPEND ONETRI_RUNTIME_BIN_FILES "${_dll}")
        endforeach()
    elseif(APPLE)
        file(GLOB ONETRI_RUNTIME_LIB_FILES
            "${_das_lib_dir}/liblibDaScriptDyn*.dylib"
            "${_das_lib_dir}/libDaScriptDyn*.dylib"
            "${_das_lib_dir}/libglfw*.dylib"
            "${_das_lib_dir}/daslang.so")
    else()
        foreach(_lib
                liblibDaScriptDyn.so
                liblibDaScriptDyn_runtime.so
                daslang.so
                libglfw.so.3.5)
            if(EXISTS "${_das_lib_dir}/${_lib}")
                list(APPEND ONETRI_RUNTIME_LIB_FILES "${_das_lib_dir}/${_lib}")
            endif()
        endforeach()
    endif()
    foreach(_needed IN LISTS ONETRI_RUNTIME_BIN_FILES ONETRI_RUNTIME_LIB_FILES)
        if(NOT EXISTS "${_needed}")
            message(FATAL_ERROR "Runtime file not found: ${_needed}")
        endif()
    endforeach()
endif()

# ---------------------------------------------------------------------------
# Compiled engine host
# ---------------------------------------------------------------------------
if(ONETRI_BUILD_HOST)
    enable_language(CXX)
    find_package(Threads REQUIRED)
    if(NOT EXISTS "${_das_include_dir}/daScript/daScript.h")
        message(FATAL_ERROR
            "daslang headers not found at ${_das_include_dir}/daScript/daScript.h. "
            "Point ONETRI_DASLANG_SDK_DIR (or ONETRI_DASLANG_INCLUDE_DIR) at an "
            "official SDK/bundle, or configure with -DONETRI_BUILD_HOST=OFF to "
            "stage only the interpreter runtime.")
    endif()
    if(NOT ONETRI_DAS_DYN_LIBRARY OR NOT ONETRI_DAS_DYN_RUNTIME_LIBRARY)
        message(FATAL_ERROR
            "libDaScriptDyn/libDaScriptDyn_runtime not found in ${_das_lib_dir}")
    endif()
    add_executable(onetri_host tools/host/onetri_host.cpp)
    add_executable(OneTri::host ALIAS onetri_host)
    target_compile_features(onetri_host PRIVATE cxx_std_17)
    target_include_directories(onetri_host PRIVATE "${_das_include_dir}")
    if(EXISTS "${ONETRI_DASLANG_SDK_DIR}/3rdparty/fmt/include")
        target_include_directories(onetri_host PRIVATE
            "${ONETRI_DASLANG_SDK_DIR}/3rdparty/fmt/include")
    endif()
    if(EXISTS "${ONETRI_DASLANG_SDK_DIR}/3rdparty/uriparser/include")
        target_include_directories(onetri_host PRIVATE
            "${ONETRI_DASLANG_SDK_DIR}/3rdparty/uriparser/include")
    endif()
    target_link_libraries(onetri_host PRIVATE
        "${ONETRI_DAS_DYN_LIBRARY}"
        "${ONETRI_DAS_DYN_RUNTIME_LIBRARY}"
        Threads::Threads
        ${CMAKE_DL_LIBS})
    set_target_properties(onetri_host PROPERTIES
        OUTPUT_NAME onetri
        RUNTIME_OUTPUT_DIRECTORY "${ONETRI_STAGE_DIR}/${ONETRI_RUNTIME_BINDIR}"
        SKIP_BUILD_RPATH TRUE
        BUILD_RPATH "\$ORIGIN/../${ONETRI_RUNTIME_LIBDIR}"
        INSTALL_RPATH "\$ORIGIN/../${ONETRI_RUNTIME_LIBDIR}"
        INSTALL_RPATH_USE_LINK_PATH FALSE)
    # CMake's automatic build-tree rpath would also record the SDK's absolute
    # lib directory in the shipped executable.  Skip it and ask the linker
    # directly for the relocatable $ORIGIN/@loader_path entry instead.
    if(APPLE)
        target_link_options(onetri_host PRIVATE
            "LINKER:-rpath,@loader_path/../${ONETRI_RUNTIME_LIBDIR}")
    elseif(UNIX)
        target_link_options(onetri_host PRIVATE
            "LINKER:-rpath,\$ORIGIN/../${ONETRI_RUNTIME_LIBDIR}")
    endif()
    if(MSVC)
        # The official daslang runtime libraries are built without RTTI.
        target_compile_options(onetri_host PRIVATE /W3 /permissive- /GR-)
    else()
        # Match the official daslang libraries: with RTTI enabled the host
        # references typeinfo symbols that liblibDaScriptDyn_runtime.so does
        # not export (for example das::LinearChunkAllocator), which fails at
        # link time on newer GCC toolchains.
        target_compile_options(onetri_host PRIVATE -Wall -Wextra -Wno-unused-parameter -fno-rtti)
    endif()
    # Multi-config generators (Visual Studio, Xcode, Ninja Multi-Config)
    # otherwise append Debug/Release/etc. to the runtime output directory.
    foreach(_cfg DEBUG RELEASE RELWITHDEBINFO MINSIZEREL)
        set_target_properties(onetri_host PROPERTIES
            RUNTIME_OUTPUT_DIRECTORY_${_cfg}
                "${ONETRI_STAGE_DIR}/${ONETRI_RUNTIME_BINDIR}")
    endforeach()
endif()

# ---------------------------------------------------------------------------
# Stage the complete runnable tree in the build directory
# ---------------------------------------------------------------------------
set(_stage_source_dirs engine game games scripts maze chat models references sounds tools)
set(_stage_source_files README.md NOTES.txt PLAN.txt run.bat check.bat
                       CMakeLists.txt CMakePresets.json)
set(_stage_modules "")
foreach(_mod IN LISTS ONETRI_DASLANG_MODULES)
    if(EXISTS "${ONETRI_DASLANG_CONTENT_DIR}/modules/${_mod}")
        list(APPEND _stage_modules "${_mod}")
    endif()
endforeach()
set(_stage_optional_content "")
foreach(_entry daslib modules skills)
    if(EXISTS "${ONETRI_DASLANG_CONTENT_DIR}/${_entry}")
        list(APPEND _stage_optional_content "${_entry}")
    endif()
endforeach()
set(_stage_has_skills OFF)
if(EXISTS "${ONETRI_DASLANG_CONTENT_DIR}/skills")
    set(_stage_has_skills ON)
endif()

# Command prefixes used by the generated launchers.  The host is the normal
# shipped entry point; the interpreter-only mode stays available for SDK
# layouts where compiling the small C++ host is not desired.
if(ONETRI_BUILD_HOST)
    set(ONETRI_RUN_PREFIX "./${ONETRI_RUNTIME_BINDIR}/onetri")
    set(ONETRI_MAIN_PREFIX "./${ONETRI_RUNTIME_BINDIR}/onetri")
    set(ONETRI_MAZE_PREFIX "./${ONETRI_RUNTIME_BINDIR}/onetri -script maze/app.das")
    set(ONETRI_CHAT_PREFIX "./${ONETRI_RUNTIME_BINDIR}/onetri -script chat/app.das")
else()
    set(ONETRI_RUN_PREFIX "./${ONETRI_RUNTIME_BINDIR}/daslang")
    set(ONETRI_MAIN_PREFIX "./${ONETRI_RUNTIME_BINDIR}/daslang engine/app.das")
    set(ONETRI_MAZE_PREFIX "./${ONETRI_RUNTIME_BINDIR}/daslang maze/app.das")
    set(ONETRI_CHAT_PREFIX "./${ONETRI_RUNTIME_BINDIR}/daslang chat/app.das")
endif()

configure_file(cmake/run.sh.in "${ONETRI_STAGE_DIR}/run.sh" @ONLY)
configure_file(cmake/check.sh.in "${ONETRI_STAGE_DIR}/check.sh" @ONLY)
configure_file(cmake/chat.sh.in "${ONETRI_STAGE_DIR}/chat.sh" @ONLY)
file(CHMOD
    "${ONETRI_STAGE_DIR}/run.sh"
    "${ONETRI_STAGE_DIR}/check.sh"
    "${ONETRI_STAGE_DIR}/chat.sh"
    PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE
                GROUP_READ GROUP_EXECUTE WORLD_READ WORLD_EXECUTE)

# Upper-case aliases consumed by StageTree.cmake.in.
set(STAGE_SOURCE_DIRS ${_stage_source_dirs})
set(STAGE_SOURCE_FILES ${_stage_source_files})
set(STAGE_MODULES ${_stage_modules})
set(STAGE_OPTIONAL_CONTENT ${_stage_optional_content})
set(STAGE_HAS_SKILLS ${_stage_has_skills})
configure_file(cmake/StageTree.cmake.in "${CMAKE_BINARY_DIR}/StageTree.cmake" @ONLY)
add_custom_target(onetri_stage ALL
    COMMAND "${CMAKE_COMMAND}" -P "${CMAKE_BINARY_DIR}/StageTree.cmake"
    COMMENT "Staging the portable OneTri runtime tree in ${ONETRI_STAGE_DIR}"
    VERBATIM)
if(TARGET onetri_host)
    add_dependencies(onetri_stage onetri_host)
endif()
add_custom_target(stage DEPENDS onetri_stage)

# Install exactly the staged tree.  This keeps install, CPack and CTest on the
# same layout instead of maintaining three subtly different file lists.
install(DIRECTORY "${ONETRI_STAGE_DIR}/" DESTINATION "."
    PATTERN "MANIFEST.txt" EXCLUDE
    PATTERN "__pycache__" EXCLUDE
    PATTERN "*.pyc" EXCLUDE)
install(SCRIPT "${CMAKE_CURRENT_SOURCE_DIR}/cmake/InstallPermissions.cmake")
install(SCRIPT "${CMAKE_CURRENT_SOURCE_DIR}/cmake/GenerateManifest.cmake")

# ---------------------------------------------------------------------------
# Portable tests: null backend, deterministic goldens, no VM devices
# ---------------------------------------------------------------------------
if(NOT ONETRI_BUILD_TESTS)
    message(WARNING
        "ONETRI_BUILD_TESTS=OFF: no CTest checks are registered (sandbox, goldens, "
        "gl_draw_guard, integrity). Do not merge a tree configured this way.")
endif()
if(ONETRI_BUILD_TESTS)
    enable_testing()
    function(onetri_add_portable_check name)
        cmake_parse_arguments(CHK "" "" "COMMAND;EXPECT" ${ARGN})
        if(NOT CHK_COMMAND)
            message(FATAL_ERROR "onetri_add_portable_check(${name}): COMMAND is required")
        endif()
        if(NOT CHK_EXPECT)
            message(FATAL_ERROR "onetri_add_portable_check(${name}): EXPECT is required")
        endif()
        set(_script "${CMAKE_BINARY_DIR}/checks/${name}.cmake")
        set(_body "set(CHECK_NAME [=[${name}]=])\n")
        string(APPEND _body "set(CHECK_STAGE [=[${ONETRI_STAGE_DIR}]=])\n")
        string(APPEND _body "set(CHECK_COMMAND)\n")
        foreach(_arg IN LISTS CHK_COMMAND)
            string(APPEND _body "list(APPEND CHECK_COMMAND [=[${_arg}]=])\n")
        endforeach()
        string(APPEND _body "set(CHECK_EXPECT)\n")
        foreach(_exp IN LISTS CHK_EXPECT)
            string(APPEND _body "list(APPEND CHECK_EXPECT [=[${_exp}]=])\n")
        endforeach()
        string(APPEND _body
            "include([=[${CMAKE_CURRENT_SOURCE_DIR}/cmake/RunCheck.cmake]=])\n")
        file(WRITE "${_script}" "${_body}")
        add_test(NAME "${name}" COMMAND "${CMAKE_COMMAND}" -P "${_script}")
        set_tests_properties("${name}" PROPERTIES LABELS "portable")
    endfunction()

    if(ONETRI_BUILD_HOST)
        set(_main
            "${ONETRI_STAGE_DIR}/${ONETRI_RUNTIME_BINDIR}/onetri${CMAKE_EXECUTABLE_SUFFIX}")
        set(_maze
            "${ONETRI_STAGE_DIR}/${ONETRI_RUNTIME_BINDIR}/onetri${CMAKE_EXECUTABLE_SUFFIX}"
            -script maze/app.das)
    else()
        # Tests run in the staged tree, so use the staged dev launcher.
        set(_main
            "${ONETRI_STAGE_DIR}/${ONETRI_RUNTIME_BINDIR}/daslang${CMAKE_EXECUTABLE_SUFFIX}"
            engine/app.das)
        set(_maze
            "${ONETRI_STAGE_DIR}/${ONETRI_RUNTIME_BINDIR}/daslang${CMAKE_EXECUTABLE_SUFFIX}"
            maze/app.das)
    endif()

    onetri_add_portable_check(engine_selftest
        COMMAND ${_main} -- -selftest
        EXPECT "SELFTEST RESULT OK")
    onetri_add_portable_check(maze_selftest
        COMMAND ${_maze} -- -selftest
        EXPECT "MZTEST RESULT OK")
    onetri_add_portable_check(engine_golden
        COMMAND ${_main} -- -backend null -menu -menu-select 1 -max-frames 1000
                -click-frame 30 -mouse-x 1279 -mouse-y 400
        EXPECT "POLYCHECK tris 1000 frames 1000"
               "STATE gs=5 score=0 lives=3 kills=0 wave=1 grazes=0 bullets=3 enemies=4")
    onetri_add_portable_check(engine_menu
        COMMAND ${_main} -- -backend null -menu -max-frames 2
        EXPECT "STATE gs=6")
    onetri_add_portable_check(maze_golden
        COMMAND ${_maze} -- -backend null -auto-solve -seed 7 -max-frames 9000
        EXPECT "POLYCHECK tris 7177 frames 7177"
               "STATE px=2.1 py=4.5 yaw=6.2 won=1 time=79.0 frames=7177 seed=7")
    if(ONETRI_BUILD_HOST)
        set(_chat "${ONETRI_STAGE_DIR}/${ONETRI_RUNTIME_BINDIR}/onetri${CMAKE_EXECUTABLE_SUFFIX}"
                  -script chat/app.das)
    else()
        set(_chat "${ONETRI_STAGE_DIR}/${ONETRI_RUNTIME_BINDIR}/daslang${CMAKE_EXECUTABLE_SUFFIX}"
                  chat/app.das)
    endif()
    onetri_add_portable_check(chat_selftest
        COMMAND ${_chat} -- -selftest
        EXPECT "CHAT SELFTEST RESULT OK")
    if(ONETRI_BUILD_HOST)
        set(_sandbox_check "${CMAKE_BINARY_DIR}/checks/sandbox_isolation.cmake")
        file(WRITE "${_sandbox_check}"
            "set(CHECK_STAGE [=[${ONETRI_STAGE_DIR}]=])\n"
            "set(CHECK_HOST [=[${ONETRI_STAGE_DIR}/${ONETRI_RUNTIME_BINDIR}/onetri${CMAKE_EXECUTABLE_SUFFIX}]=])\n"
            "include([=[${CMAKE_CURRENT_SOURCE_DIR}/cmake/SandboxCheck.cmake]=])\n")
        add_test(NAME sandbox_isolation
            COMMAND "${CMAKE_COMMAND}" -P "${_sandbox_check}")
        set_tests_properties(sandbox_isolation PROPERTIES
            LABELS "portable;sandbox"
            TIMEOUT 300)
    endif()

    # GL draw guard: exactly one glDrawArrays in the whole trusted/model tree
    # (engine/render.das).  Static, so it needs no GPU and runs everywhere.
    # Python is required for these two checks.  A missing interpreter is a
    # configure error, never a silently skipped test.
    find_program(ONETRI_PYTHON3 python3)
    if(NOT ONETRI_PYTHON3)
        message(FATAL_ERROR
            "python3 is required for the gl_draw_guard and integrity checks. "
            "Install Python 3 or configure with -DONETRI_BUILD_TESTS=OFF.")
    endif()
    add_test(NAME gl_draw_guard
        COMMAND "${ONETRI_PYTHON3}"
            "${CMAKE_CURRENT_SOURCE_DIR}/tools/gl_draw_guard.py"
            "${CMAKE_CURRENT_SOURCE_DIR}")
    set_tests_properties(gl_draw_guard PROPERTIES LABELS "portable;gl")

    # Protected-tree integrity: trusted files match tools/protected.sha256,
    # and every required test is still registered in this build directory.
    add_test(NAME integrity
        COMMAND "${ONETRI_PYTHON3}"
            "${CMAKE_CURRENT_SOURCE_DIR}/tools/integrity_check.py"
            --root "${CMAKE_CURRENT_SOURCE_DIR}"
            --build-dir "${CMAKE_BINARY_DIR}"
            --ctest "${CMAKE_CTEST_COMMAND}")
    set_tests_properties(integrity PROPERTIES LABELS "portable;integrity")

    if(ONETRI_ENABLE_VM_TESTS)
        find_program(ONETRI_XVFB_RUN xvfb-run)
        find_program(ONETRI_BASH bash)
        if(NOT ONETRI_XVFB_RUN OR NOT ONETRI_BASH)
            message(FATAL_ERROR
                "ONETRI_ENABLE_VM_TESTS=ON needs xvfb-run and bash. They are "
                "deliberately not required for the portable build.")
        endif()
        add_test(NAME vm_full_regression
            COMMAND "${ONETRI_BASH}" "${CMAKE_CURRENT_SOURCE_DIR}/tools/verify_all.sh")
        set_tests_properties(vm_full_regression PROPERTIES
            LABELS "vm;gl;web"
            WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
            TIMEOUT 3600)
        add_custom_target(vm_verify
            COMMAND "${CMAKE_COMMAND}" -E env
                    "ONETRI_WORKSPACE=${CMAKE_CURRENT_SOURCE_DIR}"
                    "${ONETRI_BASH}" "${CMAKE_CURRENT_SOURCE_DIR}/tools/verify_all.sh"
            WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
            USES_TERMINAL
            COMMENT "Running the optional VM-only Xvfb/llvmpipe/Node regression stand")
    endif()
endif()

# ---------------------------------------------------------------------------
# CPack: relocatable archive with the historical top-level onetri/ directory
# ---------------------------------------------------------------------------
set(CPACK_PACKAGE_NAME "onetri")
set(CPACK_PACKAGE_VENDOR "OneTri")
set(CPACK_PACKAGE_VERSION "${PROJECT_VERSION}")
set(CPACK_PACKAGE_DESCRIPTION_SUMMARY
    "OneTri 2022 triangle game and Forest Maze on the daslang runtime")
set(CPACK_PACKAGE_INSTALL_DIRECTORY "onetri")
set(CPACK_RESOURCE_FILE_README "${CMAKE_CURRENT_SOURCE_DIR}/README.md")
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    set(_pkg_arch "x86_64")
elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "^(aarch64|ARM64|arm64)$")
    set(_pkg_arch "arm64")
else()
    set(_pkg_arch "${CMAKE_SYSTEM_PROCESSOR}")
endif()
string(TOLOWER "${CMAKE_SYSTEM_NAME}" _pkg_os)
set(CPACK_PACKAGE_FILE_NAME "onetri-${PROJECT_VERSION}-${_pkg_os}-${_pkg_arch}")
set(CPACK_GENERATOR "ZIP")
set(CPACK_INCLUDE_TOPLEVEL_DIRECTORY OFF)
set(CPACK_PACKAGING_INSTALL_PREFIX "/onetri")
set(CPACK_PACKAGE_DIRECTORY "${CMAKE_BINARY_DIR}/packages")
set(CPACK_VERBATIM_VARIABLES YES)
include(CPack)
# `cmake --build build --target package` must stage the runtime first; the
# CPack-generated target otherwise only knows about the install rules.
if(TARGET package)
    add_dependencies(package onetri_stage)
endif()

add_custom_target(onetri_verify_package
    COMMAND "${CMAKE_CPACK_COMMAND}" --config "${CMAKE_BINARY_DIR}/CPackConfig.cmake"
    COMMAND "${CMAKE_COMMAND}"
            "-DPACKAGE_GLOB=${CPACK_PACKAGE_DIRECTORY}/onetri-*.zip"
            "-DVERIFY_TEMP_DIR=${ONETRI_TEMP_DIR}/package-check"
            -P "${CMAKE_CURRENT_SOURCE_DIR}/cmake/VerifyPackage.cmake"
    DEPENDS onetri_stage
    USES_TERMINAL
    COMMENT "Packing and verifying a relocatable OneTri archive")
add_custom_target(verify_package DEPENDS onetri_verify_package)

message(STATUS "OneTri portable build")
message(STATUS "  daslang SDK:     ${ONETRI_DASLANG_SDK_DIR}")
message(STATUS "  script content:  ${ONETRI_DASLANG_CONTENT_DIR}")
message(STATUS "  stage tree:      ${ONETRI_STAGE_DIR}")
message(STATUS "  install prefix:  ${CMAKE_INSTALL_PREFIX}")
message(STATUS "  compiled host:   ${ONETRI_BUILD_HOST}")
message(STATUS "  VM-only tests:   ${ONETRI_ENABLE_VM_TESTS}")
