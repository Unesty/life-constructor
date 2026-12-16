# Shared body for generated CTest scripts.  Expected strings are literal
# substrings, not regular expressions.
if(NOT DEFINED CHECK_STAGE OR NOT DEFINED CHECK_COMMAND)
    message(FATAL_ERROR "RunCheck.cmake needs CHECK_STAGE and CHECK_COMMAND")
endif()
if(CMAKE_HOST_UNIX)
    set(ENV{LD_LIBRARY_PATH} "${CHECK_STAGE}/lib:$ENV{LD_LIBRARY_PATH}")
endif()
if(APPLE)
    set(ENV{DYLD_LIBRARY_PATH} "${CHECK_STAGE}/lib:$ENV{DYLD_LIBRARY_PATH}")
endif()
execute_process(
    COMMAND ${CHECK_COMMAND}
    WORKING_DIRECTORY "${CHECK_STAGE}"
    RESULT_VARIABLE _rc
    OUTPUT_VARIABLE _out
    ERROR_VARIABLE _err
    TIMEOUT 300)
set(_text "${_out}\n${_err}")
if(NOT _rc EQUAL 0)
    message(FATAL_ERROR "${CHECK_NAME} exited ${_rc}\n${_text}")
endif()
foreach(_expected IN LISTS CHECK_EXPECT)
    string(FIND "${_text}" "${_expected}" _at)
    if(_at LESS 0)
        message(FATAL_ERROR
            "${CHECK_NAME}: missing expected text: ${_expected}\n${_text}")
    endif()
endforeach()
message(STATUS "${CHECK_NAME}: PASS")
