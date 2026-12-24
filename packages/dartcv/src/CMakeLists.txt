cmake_minimum_required(VERSION 3.15)

project(dartcv_library VERSION 1.0.0 LANGUAGES C CXX)
set(LIBRARY_NAME "dartcv")

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_C_STANDARD 99)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS TRUE)

# must include
# option(DARTCV_WITH_CORE "Include core module of opencv" ON)
option(DARTCV_WITH_CALIB3D "Include calib3d module of opencv" ON)
option(DARTCV_WITH_DNN "Include dnn module of opencv" ON)
option(DARTCV_WITH_FEATURES2D "Include features2d module of opencv" ON)
option(DARTCV_WITH_FREETYPE "Include freetype" OFF)
option(DARTCV_WITH_FLANN "Include flann module of opencv" ON)
option(DARTCV_WITH_HIGHGUI "Include highgui module of opencv" OFF)
option(DARTCV_WITH_IMGCODECS "Include imgcodecs module of opencv" ON)
option(DARTCV_WITH_IMGPROC "Include imgproc module of opencv" ON)
option(DARTCV_WITH_OBJDETECT "Include objdetect module of opencv" ON)
option(DARTCV_WITH_PHOTO "Include photo module of opencv" ON)
option(DARTCV_WITH_STITCHING "Include stitching module of opencv" ON)
option(DARTCV_WITH_VIDEO "Include video module of opencv" ON)
option(DARTCV_WITH_VIDEOIO "Include videoio module of opencv" OFF)
option(DARTCV_WITH_GAPI "Include gapi of opencv" OFF) # TODO: not finished
option(DARTCV_WITH_ML "Include ml module" OFF)

# Contrib
option(DARTCV_WITH_ARUCO "Include aruco module" OFF)
option(DARTCV_WITH_IMG_HASH "Include img_hash module" OFF)
option(DARTCV_WITH_QUALITY "Include quality module" OFF)
option(DARTCV_WITH_WECHAT_QRCODE "Include wechat_qrcode module" OFF)
option(DARTCV_WITH_XIMGPROC "Include ximgproc module" OFF)
option(DARTCV_WITH_XOBJDETECT "Include xobjdetect module" OFF)

option(DARTCV_ENABLE_INSTALL "Enable install" OFF)
option(DARTCV_BUILD_OPENCV_FROM_SOURCE "Build opencv from source" ON)
option(DARTCV_DISABLE_DOWNLOAD_OPENCV "Disable download opencv" OFF)

option(BUILD_WITH_STATIC_CRT "Build with static CRT" ON)

# ---------------------------------------------------------------------------
# Tree shaking / dead-code elimination
# ---------------------------------------------------------------------------
# DARTCV_TREESHAKE: compile one section per function/data item, so a link that
# only exports the symbols the Dart code uses can garbage-collect the rest.
# DARTCV_TREESHAKE_LINK: also add the `dartcv_treeshake` target, which is the
# library `hook/link.dart` builds with the keep-list of the *current* build
# (`package:native_toolchain_cmake`'s `dntcm_add_treeshake_target`). Only set for
# AOT tree-shaking builds: it costs a second compile pass and is useless without
# that keep-list, which only the link hook has.
option(DARTCV_TREESHAKE "Enable linker dead-code elimination for dartcv" OFF)
option(DARTCV_TREESHAKE_LINK "Add the treeshake target link.dart builds" OFF)

get_filename_component(PROJ_DIR ${CMAKE_CURRENT_SOURCE_DIR} DIRECTORY)

macro(_find_version _version_var _version_file _regex_find _regex_replace)
  # read versions
  if(EXISTS ${_version_file})
    file(STRINGS ${_version_file} _version_string REGEX ${_regex_find})
    string(REGEX REPLACE ${_regex_replace} "\\1" _version_string "${_version_string}")
    set(${_version_var} "${_version_string}")
  else()
    message(FATAL_ERROR "file ${_version_file} not found!")
  endif()
endmacro()

_find_version(PROJECT_VERSION "${PROJ_DIR}/pubspec.yaml" "^version: (.+)*$" "version: (.+)*$")

# The pubspec records the OpenCV this package is developed against, and is the
# default. A caller that asked for a different one — -DOPENCV_VERSION, or
# `opencv_version` in a project's hooks — has already set it, so reading the
# pubspec here would silently discard that choice.
if(NOT OPENCV_VERSION)
  _find_version(OPENCV_VERSION "${PROJ_DIR}/pubspec.yaml" "^opencv_version: (.+)*$" "opencv_version: (.+)*$")
endif()

# Set OpenCV version
if(NOT OPENCV_VERSION)
  set(OPENCV_VERSION "4.12.0")
endif()

if(NOT DARTCV_OPENCV_VERSION)
  set(DARTCV_OPENCV_VERSION "4.12.0.0")
endif()

# Oldest OpenCV whose headers provide every API dartcv calls. Verified by
# building dartcv against 4.8.1, 4.10.0, 4.11.0 and 4.12.0.
set(DARTCV_MIN_OPENCV_VERSION "4.12")

message(STATUS "dartcv Version: ${PROJECT_VERSION}")
message(STATUS "OpenCV Version: ${OPENCV_VERSION}")
message(STATUS "OpenCV Prebuilt Version: ${DARTCV_OPENCV_VERSION}")

if(MSVC)
  add_compile_definitions(_USE_MATH_DEFINES)
endif()

if(MSVC AND BUILD_WITH_STATIC_CRT)
  if(CMAKE_BUILD_TYPE STREQUAL "Debug")
    set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreadedDebug" CACHE STRING "MSVC runtime library" FORCE)
  else()
    set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded" CACHE STRING "MSVC runtime library" FORCE)
  endif()
endif()

# Include FFmpeg configuration from separate file
#include(cmake/ffmpeg_options.cmake)

# ============ download and prepare OpenCV =========
# Avoid warning about DOWNLOAD_EXTRACT_TIMESTAMP in CMake 3.24:
if(CMAKE_VERSION VERSION_GREATER_EQUAL "3.24.0")
  cmake_policy(SET CMP0135 NEW)
endif()

if(UNIX AND NOT ANDROID)
  find_package(Iconv REQUIRED)
endif()

include(FetchContent)

# Build from source
if(DARTCV_BUILD_OPENCV_FROM_SOURCE)
  # Same floor as the pre-built and bring-your-own paths: building an older
  # OpenCV from source succeeds and then fails to compile dartcv against it.
  if(OPENCV_VERSION VERSION_LESS DARTCV_MIN_OPENCV_VERSION)
    message(FATAL_ERROR
      "dartcv requires OpenCV ${DARTCV_MIN_OPENCV_VERSION} or newer, "
      "but was asked to build ${OPENCV_VERSION} from source."
    )
  endif()

  include(cmake/opencv_options.cmake)

  if(DARTCV_WITH_ARUCO
    OR DARTCV_WITH_IMG_HASH
    OR DARTCV_WITH_QUALITY
    OR DARTCV_WITH_WECHAT_QRCODE
    OR DARTCV_WITH_XIMGPROC
    OR DARTCV_WITH_XOBJDETECT
  )
    FetchContent_Declare(
      opencv_contrib
      URL https://github.com/opencv/opencv_contrib/archive/refs/tags/${OPENCV_VERSION}.tar.gz
    )
    FetchContent_MakeAvailable(opencv_contrib)
    set(OPENCV_EXTRA_MODULES_PATH ${opencv_contrib_SOURCE_DIR}/modules CACHE PATH "Path to opencv_contrib modules" FORCE)
  endif()

  # Apply OpenCV 4.x compatibility patches (e.g. iOS 15+ AVFoundation
  # VideoCapture fix from opencv/opencv#31507, which is not backported to 4.x).
  # Restricted strictly to OpenCV 4.x so 5.x builds remain untouched.
  # FetchContent only re-runs PATCH_COMMAND when it populates the source or when
  # the command itself changes, so the patch script's hash is part of the
  # command: editing the patch re-applies it to an already-populated cached
  # build tree instead of silently testing the old patch.
  set(_opencv_4_ios15_patch_args)
  if(OPENCV_VERSION VERSION_GREATER_EQUAL "4.0" AND OPENCV_VERSION VERSION_LESS "5.0")
    set(_opencv_4_ios15_patch_script "${CMAKE_CURRENT_SOURCE_DIR}/cmake/patch_opencv_4x.cmake")
    file(SHA256 "${_opencv_4_ios15_patch_script}" _opencv_4_ios15_patch_hash)
    if(CMAKE_SYSTEM_NAME MATCHES "^(iOS|visionOS|tvOS)$")
      set(_opencv_4_ios15_patch_strict ON)
    else()
      set(_opencv_4_ios15_patch_strict OFF)
    endif()
    set(_opencv_4_ios15_patch_args
      PATCH_COMMAND "${CMAKE_COMMAND}"
        "-DOPENCV_4_IOS15_PATCH_HASH=${_opencv_4_ios15_patch_hash}"
        "-DOPENCV_4_IOS15_PATCH_STRICT=${_opencv_4_ios15_patch_strict}"
        -P "${_opencv_4_ios15_patch_script}"
    )
  endif()

  FetchContent_Declare(
    opencv
    URL https://github.com/opencv/opencv/archive/refs/tags/${OPENCV_VERSION}.tar.gz
    ${_opencv_4_ios15_patch_args}
  )
  FetchContent_MakeAvailable(opencv)
  set(DARTCV_DEP_INCLUDE_DIRS
    ${OpenCV_INCLUDE_DIRS}
    ${OPENCV_CONFIG_FILE_INCLUDE_DIR}
    ${OPENCV_MODULE_opencv_LOCATION}/include
    ${OPENCV_MODULE_opencv_core_LOCATION}/include
    ${OPENCV_MODULE_opencv_calib3d_LOCATION}/include
    ${OPENCV_MODULE_opencv_dnn_LOCATION}/include
    ${OPENCV_MODULE_opencv_features2d_LOCATION}/include
    ${OPENCV_MODULE_opencv_flann_LOCATION}/include
    ${OPENCV_MODULE_opencv_gapi_LOCATION}/include
    ${OPENCV_MODULE_opencv_highgui_LOCATION}/include
    ${OPENCV_MODULE_opencv_imgcodecs_LOCATION}/include
    ${OPENCV_MODULE_opencv_imgproc_LOCATION}/include
    ${OPENCV_MODULE_opencv_ml_LOCATION}/include
    ${OPENCV_MODULE_opencv_objdetect_LOCATION}/include
    ${OPENCV_MODULE_opencv_photo_LOCATION}/include
    ${OPENCV_MODULE_opencv_stitching_LOCATION}/include
    ${OPENCV_MODULE_opencv_video_LOCATION}/include
    ${OPENCV_MODULE_opencv_videoio_LOCATION}/include
    # contrib
    ${OPENCV_MODULE_opencv_aruco_LOCATION}/include
    ${OPENCV_MODULE_opencv_img_hash_LOCATION}/include
    ${OPENCV_MODULE_opencv_quality_LOCATION}/include
    ${OPENCV_MODULE_opencv_wechat_qrcode_LOCATION}/include
    ${OPENCV_MODULE_opencv_ximgproc_LOCATION}/include
    ${OPENCV_MODULE_opencv_xobjdetect_LOCATION}/include
    # ${freetype_SOURCE_DIR}/include
    # ${harfbuzz_SOURCE_DIR}/src
  )
  # download prebuilt opencv static library
else()
  include(cmake/download_setup_opencv.cmake)
  set(DARTCV_DEP_INCLUDE_DIRS
    ${OpenCV_INCLUDE_DIRS})
endif()

# ============ OpenCV setup finished ==============


set(DARTCV_INCLUDE_DIRS ${CMAKE_CURRENT_SOURCE_DIR} CACHE INTERNAL "DARTCV_INCLUDE_DIRS")

if(DARTCV_WITH_FREETYPE)
  set(FT_DISABLE_ZLIB ON CACHE BOOL "")
  set(FT_DISABLE_BZIP2 ON CACHE BOOL "")
  set(FT_DISABLE_HARFBUZZ ON CACHE BOOL "")
  set(FT_DISABLE_PNG ON CACHE BOOL "")
  set(FT_DISABLE_BROTLI ON CACHE BOOL "")
  set(HB_BUILD_SUBSET OFF CACHE BOOL "")
  set(HB_HAVE_FREETYPE ON CACHE BOOL "")
  set(HB_BUILD_TESTS OFF CACHE BOOL "" FORCE)
  set(CMAKE_POSITION_INDEPENDENT_CODE ON) # -fPIC

  FetchContent_Declare(
    libharfbuzz
    GIT_REPOSITORY https://github.com/harfbuzz/harfbuzz.git
    GIT_TAG 8.4.0
    GIT_SHALLOW TRUE
  )

  FetchContent_Declare(
    libfreetype
    GIT_REPOSITORY https://github.com/freetype/freetype.git
    GIT_TAG VER-2-13-2
    GIT_SHALLOW TRUE
  )

  FetchContent_MakeAvailable(libfreetype libharfbuzz)
endif()

add_subdirectory(dartcv)

if(DARTCV_ENABLE_INSTALL)
  set(ROOT_PROJECT_DIR ${CMAKE_CURRENT_SOURCE_DIR})

  if (ANDROID)
    message(STATUS "Installing ${FFMPEG_LIB_PATHS} to ${CMAKE_INSTALL_PREFIX}")
    file(COPY ${FFMPEG_LIB_PATHS} DESTINATION ${CMAKE_INSTALL_PREFIX}/${ANDROID_ABI})
  endif ()

  # install
  install(DIRECTORY ${ROOT_PROJECT_DIR}/dartcv
    DESTINATION ${CMAKE_INSTALL_PREFIX}/include
    COMPONENT header_files
    FILES_MATCHING
    PATTERN "*.h"
    PATTERN "t.h" EXCLUDE
    PATTERN "test" EXCLUDE
    PATTERN "build" EXCLUDE
  )

  install(TARGETS dartcv
    DESTINATION ${CMAKE_INSTALL_PREFIX}/lib
    COMPONENT target_libs
  )

  install(FILES ${FFMPEG_LIB_PATHS}
    DESTINATION ${CMAKE_INSTALL_PREFIX}/lib
    COMPONENT ffmpeg_libs
  )
endif()
