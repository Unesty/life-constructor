# Download and extract the official daslang SDK into ONETRI_DOWNLOAD_DIR.
# This file is included by CMakeLists.txt; all inputs are cache variables.
set(_dl_platform "")
if(CMAKE_SYSTEM_NAME STREQUAL "Linux"
   AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    set(_dl_platform "linux-x86_64")
elseif(CMAKE_SYSTEM_NAME STREQUAL "Windows"
       AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    set(_dl_platform "windows-x86_64")
endif()

set(_dl_url "${ONETRI_DASLANG_BUNDLE_URL}")
if(_dl_url STREQUAL "")
    if(_dl_platform STREQUAL "")
        message(FATAL_ERROR
            "Automatic daslang download is not defined for "
            "${CMAKE_SYSTEM_NAME}/${CMAKE_SYSTEM_PROCESSOR}. Download an SDK "
            "for this platform and pass -DONETRI_DASLANG_SDK_DIR=/path/to/sdk, "
            "or set ONETRI_DASLANG_BUNDLE_URL explicitly.")
    endif()
    set(_dl_url
        "https://github.com/GaijinEntertainment/daScript/releases/download/v${ONETRI_DASLANG_VERSION}/daslang-bundle-${_dl_platform}.zip")
endif()
if(_dl_platform STREQUAL "")
    set(_dl_platform "custom")
endif()

set(_dl_archive
    "${ONETRI_DOWNLOAD_DIR}/daslang-${ONETRI_DASLANG_VERSION}-${_dl_platform}.zip")
set(_dl_root "${ONETRI_DOWNLOAD_DIR}/daslang-${ONETRI_DASLANG_VERSION}-${_dl_platform}")

# Known release digest for the Linux v0.6.5 SDK used by this project.  A
# caller can override it with ONETRI_DASLANG_BUNDLE_SHA256.
set(_dl_expected "${ONETRI_DASLANG_BUNDLE_SHA256}")
if(_dl_expected STREQUAL "" AND _dl_platform STREQUAL "linux-x86_64"
   AND ONETRI_DASLANG_VERSION STREQUAL "0.6.5"
   AND ONETRI_DASLANG_BUNDLE_URL STREQUAL "")
    set(_dl_expected "200729d7506a1d799f0c63d270ffa13f4c4409375a02e16d911c8e70e990ee2c")
endif()

set(_dl_need_download ON)
if(EXISTS "${_dl_archive}" AND NOT _dl_expected STREQUAL "")
    file(SHA256 "${_dl_archive}" _dl_have)
    if(_dl_have STREQUAL _dl_expected)
        set(_dl_need_download OFF)
    endif()
elseif(EXISTS "${_dl_archive}")
    # No digest is known for this custom URL/version; reuse the cached file.
    set(_dl_need_download OFF)
endif()
if(_dl_need_download)
    message(STATUS "Downloading daslang SDK: ${_dl_url}")
    set(_dl_tmp "${_dl_archive}.part")
    file(DOWNLOAD "${_dl_url}" "${_dl_tmp}" SHOW_PROGRESS STATUS _dl_status)
    list(GET _dl_status 0 _dl_code)
    list(GET _dl_status 1 _dl_message)
    if(NOT _dl_code EQUAL 0)
        file(REMOVE "${_dl_tmp}")
        message(FATAL_ERROR
            "Could not download the daslang SDK (${_dl_message}). "
            "Download it manually and pass ONETRI_DASLANG_SDK_DIR, or provide "
            "ONETRI_DASLANG_BUNDLE_URL. URL: ${_dl_url}")
    endif()
    if(NOT _dl_expected STREQUAL "")
        file(SHA256 "${_dl_tmp}" _dl_have)
        if(NOT _dl_have STREQUAL _dl_expected)
            file(REMOVE "${_dl_tmp}")
            message(FATAL_ERROR
                "daslang SDK SHA-256 mismatch: expected ${_dl_expected}, "
                "got ${_dl_have}")
        endif()
    endif()
    file(RENAME "${_dl_tmp}" "${_dl_archive}")
endif()

set(_dl_sdk "")
if(EXISTS "${_dl_root}/bin/daslang" OR EXISTS "${_dl_root}/bin/daslang.exe")
    set(_dl_sdk "${_dl_root}")
else()
    file(MAKE_DIRECTORY "${_dl_root}")
    message(STATUS "Extracting daslang SDK into ${_dl_root}")
    file(ARCHIVE_EXTRACT INPUT "${_dl_archive}" DESTINATION "${_dl_root}")
    if(EXISTS "${_dl_root}/bin/daslang" OR EXISTS "${_dl_root}/bin/daslang.exe")
        set(_dl_sdk "${_dl_root}")
    else()
        file(GLOB _dl_children RELATIVE "${_dl_root}" "${_dl_root}/*")
        foreach(_child IN LISTS _dl_children)
            if(EXISTS "${_dl_root}/${_child}/bin/daslang"
               OR EXISTS "${_dl_root}/${_child}/bin/daslang.exe")
                set(_dl_sdk "${_dl_root}/${_child}")
            endif()
        endforeach()
    endif()
endif()
if(_dl_sdk STREQUAL "")
    message(FATAL_ERROR "Extracted archive has no bin/daslang: ${_dl_archive}")
endif()
set(ONETRI_DASLANG_SDK_DIR "${_dl_sdk}")
message(STATUS "Using downloaded daslang SDK: ${ONETRI_DASLANG_SDK_DIR}")
