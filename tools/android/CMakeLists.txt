cmake_minimum_required(VERSION 3.22)
project(onetri CXX C)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
# daslang libs build with -fno-rtti; our TUs must match or the linker
# hits undefined typeinfo for the das base classes
add_compile_options(-fno-rtti)

# Local builds default to /var/tmp/android; CI supplies the same paths
# through the environment (or -DDAS/-DNDK).
set(_das_default "/var/tmp/android/dascript")
if(DEFINED ENV{ANDROID_DAS_ROOT})
    set(_das_default "$ENV{ANDROID_DAS_ROOT}")
endif()
set(DAS "${_das_default}" CACHE PATH "patched daScript source tree")
set(_ndk_default "/var/tmp/android/ndk")
if(DEFINED ENV{ANDROID_NDK_DIR})
    set(_ndk_default "$ENV{ANDROID_NDK_DIR}")
endif()
set(NDK "${_ndk_default}" CACHE PATH "Android NDK root")
set(DASBD "${DAS}/build_android" CACHE PATH "dascript build dir")
set(MA "${DASBD}/_deps/miniaudio-src")

# The GLES3-host platform macro must reach EVERY static lib compiled here
# (the runtime library is built by mkandroid.sh with the same define),
# so define it before creating any target below.
add_compile_definitions(ONETRI_GLES3_HOST)

# android_native_app_glue (the NativeActivity C glue)
add_library(appglue STATIC ${NDK}/sources/android/native_app_glue/android_native_app_glue.c)
target_include_directories(appglue INTERFACE ${NDK}/sources/android/native_app_glue)
target_compile_options(appglue PRIVATE -w)

# dasOpenGL static (the GLES3 native binding; desktop_stubs excluded - the
# real gl* come from libGLESv3, like the emscripten build)
file(GLOB DAS_OPENGL_SRC ${DAS}/modules/dasOpenGL/src/*.cpp)
list(FILTER DAS_OPENGL_SRC EXCLUDE REGEX "desktop_stubs")
add_library(dasopengl STATIC ${DAS_OPENGL_SRC})
target_include_directories(dasopengl PRIVATE
    ${DAS}/include ${DAS}/3rdparty/fmt/include ${DAS}/3rdparty/uriparser/include
    ${DASBD}/include ${DAS}/modules/dasOpenGL/src)

# dasStbImage static (opengl_boost requires the native stbimage module)
set(DAS_STB ${DAS}/modules/dasStbImage/src)
add_library(dasstbimage STATIC
    ${DAS_STB}/dasStbImage_impl.cpp ${DAS_STB}/dasStbImage.cpp
    ${DAS_STB}/dasRaster.cpp
    ${DAS_STB}/dasStbTrueType_impl.cpp ${DAS_STB}/dasStbTrueType.cpp)
target_include_directories(dasstbimage PRIVATE
    ${DAS}/include ${DAS}/3rdparty/fmt/include ${DAS}/3rdparty/uriparser/include
    ${DASBD}/include ${DAS_STB})
target_compile_options(dasstbimage PRIVATE -w)

add_library(onetri SHARED onetri_android.cpp)
# The emulator CI build reads back the framebuffer to diagnose rendering
# regressions; the phone builds stay free of that per-frame debug cost.
if(ANDROID_ABI STREQUAL "x86_64")
    target_compile_definitions(onetri PRIVATE ONETRI_DEBUG_PROBE)
endif()
# NativeActivity looks ANativeActivity_onCreate up by name at load time;
# nothing references it, so force the glue object into the link
target_link_options(onetri PRIVATE "-uANativeActivity_onCreate")
target_include_directories(onetri PRIVATE
    ${DAS}/include
    ${DAS}/3rdparty/fmt/include
    ${DAS}/3rdparty/uriparser/include
    ${DASBD}/include
    ${DAS}/modules/dasAudio/src
    ${DAS}/modules/dasAudio/cipic-hrtf/include
    ${DAS}/modules/dasAudio/cipic-hrtf/source
    ${DAS}/modules/dasMinfft/minfft
    ${MA}
    ${DAS}/modules/dasOpenGL/src
    ${DAS}/modules/dasStbImage/src)

target_link_libraries(onetri
    appglue
    -Wl,--start-group
    ${DAS}/lib/liblibDaScript.a
    ${DAS}/lib/liblibDaScript_runtime.a
    ${DAS}/lib/liblibUriParser.a
    ${DAS}/lib/liblibDasModuleAudio.a
    dasopengl
    dasstbimage
    -Wl,--end-group
    EGL
    GLESv3
    android
    log
    aaudio
    OpenSLES
    z)
