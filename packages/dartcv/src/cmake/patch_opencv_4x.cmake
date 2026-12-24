# Patches applied to OpenCV 4.x sources fetched via FetchContent.
#
# 1. modules/videoio/src/cap_avfoundation.mm (rainyl/opencv_dart#478):
#    On iOS 15+ (and visionOS) builds, CvCaptureFile::CvCaptureFile uses
#    `-[AVAsset loadTracksWithMediaType:completionHandler:]` asynchronously,
#    immediately returning with `started == 0`, checks `if (err != nil)`
#    (inverted), and drains `localpool` from the completion handler thread.
#    Upstream fixed this on OpenCV 5.x (opencv/opencv#31507) and does not
#    backport to 4.x. Wait synchronously via a dispatch semaphore on the
#    calling thread, fix the error check, retain tracks across the handler's
#    autorelease pool, and let the calling thread run `handleTracks` and drain
#    `localpool`.
#
# Invoked as FetchContent's PATCH_COMMAND (working directory = OpenCV source
# root), or directly with -DOPENCV_SOURCE_DIR=<path>. Must remain idempotent
# across re-configures on cached build trees and cross-platform (no external
# `patch` or `git` binary required).
# `src/CMakeLists.txt` passes -DOPENCV_4_IOS15_PATCH_HASH=<sha256 of this script> so
# FetchContent sees the command change and re-runs it after an edit, and
# -DOPENCV_4_IOS15_PATCH_STRICT=ON on iOS/visionOS/tvOS, where a source layout this
# script does not recognize is a fatal error rather than a warning.

if(NOT DEFINED OPENCV_SOURCE_DIR)
  set(OPENCV_SOURCE_DIR "${CMAKE_CURRENT_BINARY_DIR}")
endif()
if(NOT DEFINED OPENCV_4_IOS15_PATCH_STRICT)
  set(OPENCV_4_IOS15_PATCH_STRICT OFF)
endif()

set(_avf_file "${OPENCV_SOURCE_DIR}/modules/videoio/src/cap_avfoundation.mm")
if(NOT EXISTS "${_avf_file}")
  message(FATAL_ERROR "[dartcv] Expected OpenCV 4.x source file not found: ${_avf_file}")
endif()

file(READ "${_avf_file}" _avf_content)
string(REPLACE "\r\n" "\n" _avf_content "${_avf_content}")

set(_avf_old [=[
        [mAsset loadTracksWithMediaType:AVMediaTypeVideo completionHandler:^(NSArray<AVAssetTrack *>* tracks, NSError* err) {
            if (err != nil) {
                handleTracks(tracks, filename);
            }
            [localpool drain];
        }];
        return;]=])

set(_avf_new [=[
        __block NSArray<AVAssetTrack *>* loadedTracks = nil;
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        [mAsset loadTracksWithMediaType:AVMediaTypeVideo completionHandler:^(NSArray<AVAssetTrack *>* tracks, NSError* err) {
            if (err == nil && tracks != nil) {
                loadedTracks = [tracks retain];
            }
            dispatch_semaphore_signal(sem);
        }];
        dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
        dispatch_release(sem);
        handleTracks(loadedTracks, filename);
        [loadedTracks release];]=])

string(FIND "${_avf_content}" "${_avf_old}" _old_idx)
if(NOT _old_idx EQUAL -1)
  string(REPLACE "${_avf_old}" "${_avf_new}" _avf_patched "${_avf_content}")
  if(CMAKE_VERSION VERSION_GREATER_EQUAL "3.18")
    # Write with explicit LF endings so Windows text-mode I/O does not convert
    # LF to CRLF. `@ONLY` performs single-pass substitution on `@_avf_out@`
    # and leaves Objective-C `@...` tokens inside the variable intact.
    # `file(CONFIGURE)` always appends a trailing newline, so strip one if
    # already present to preserve the file's exact ending.
    string(REGEX REPLACE "\n$" "" _avf_out "${_avf_patched}")
    file(CONFIGURE OUTPUT "${_avf_file}" CONTENT "@_avf_out@" @ONLY NEWLINE_STYLE LF)
  else()
    file(WRITE "${_avf_file}" "${_avf_patched}")
  endif()
  message(STATUS "[dartcv] Patched OpenCV 4.x modules/videoio/src/cap_avfoundation.mm for iOS 15+ VideoCapture")
else()
  string(FIND "${_avf_content}" "${_avf_new}" _new_idx)
  string(FIND "${_avf_content}" "dispatch_semaphore_wait(loaded, DISPATCH_TIME_FOREVER);" _upstream_idx)
  if(NOT _new_idx EQUAL -1)
    message(STATUS "[dartcv] OpenCV modules/videoio/src/cap_avfoundation.mm is already patched")
  elseif(NOT _upstream_idx EQUAL -1)
    message(STATUS "[dartcv] OpenCV modules/videoio/src/cap_avfoundation.mm already has the upstream synchronous fix")
  elseif(OPENCV_4_IOS15_PATCH_STRICT)
    message(FATAL_ERROR
      "[dartcv] Expected iOS 15+ loadTracksWithMediaType block was not found in ${_avf_file}, "
      "and the file is not recognized as already fixed. Refusing to build an iOS/visionOS binary "
      "with the broken VideoCapture path; update src/cmake/patch_opencv_4x.cmake for this OpenCV version."
    )
  else()
    message(WARNING
      "[dartcv] Expected iOS 15+ loadTracksWithMediaType block was not found in ${_avf_file}; "
      "skipping cap_avfoundation.mm patch."
    )
  endif()
endif()
