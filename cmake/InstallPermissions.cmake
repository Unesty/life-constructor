# install(DIRECTORY) normalises file modes to 0644 on Unix.  Restore the
# executable bits the portable package needs; this runs both for a normal
# `cmake --install` and inside CPack's staging directory.
set(_root "$ENV{DESTDIR}${CMAKE_INSTALL_PREFIX}")
set(_exec_perms
    OWNER_READ OWNER_WRITE OWNER_EXECUTE
    GROUP_READ GROUP_EXECUTE
    WORLD_READ WORLD_EXECUTE)
foreach(_file run.sh check.sh chat.sh
              bin/onetri bin/onetri.exe
              bin/daslang bin/daslang.exe)
    if(EXISTS "${_root}/${_file}")
        file(CHMOD "${_root}/${_file}" PERMISSIONS ${_exec_perms})
    endif()
endforeach()
file(GLOB _runtime_libs
    "${_root}/lib/*.so" "${_root}/lib/*.so.*"
    "${_root}/lib/*.dylib" "${_root}/lib/*.dll"
    "${_root}/bin/*.dll")
if(_runtime_libs)
    file(CHMOD ${_runtime_libs} PERMISSIONS ${_exec_perms})
endif()
