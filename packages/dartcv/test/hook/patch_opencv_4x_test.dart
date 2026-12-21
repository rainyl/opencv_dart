@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

const _brokenSnippet = r'''
    if ( mAsset == nil ) {
        fprintf(stderr, "OpenCV: Couldn't read movie file \"%s\"\n", filename);
        [localpool drain];
        started = 0;
        return;
    }

// Available since iOS 15
#if TARGET_OS_VISION || (defined(__IPHONE_OS_VERSION_MIN_REQUIRED) && __IPHONE_OS_VERSION_MIN_REQUIRED >= 150000)
    if (@available(iOS 15, *)) {
        [mAsset loadTracksWithMediaType:AVMediaTypeVideo completionHandler:^(NSArray<AVAssetTrack *>* tracks, NSError* err) {
            if (err != nil) {
                handleTracks(tracks, filename);
            }
            [localpool drain];
        }];
        return;
    } else {
#if !TARGET_OS_VISION
        NSArray *tracks = [mAsset tracksWithMediaType:AVMediaTypeVideo];
        handleTracks(tracks, filename);
#endif
    }
#else
    NSArray *tracks = [mAsset tracksWithMediaType:AVMediaTypeVideo];
    handleTracks(tracks, filename);
#endif
    [localpool drain];
}
''';

const _expectedPatchedSnippet = r'''
    if ( mAsset == nil ) {
        fprintf(stderr, "OpenCV: Couldn't read movie file \"%s\"\n", filename);
        [localpool drain];
        started = 0;
        return;
    }

// Available since iOS 15
#if TARGET_OS_VISION || (defined(__IPHONE_OS_VERSION_MIN_REQUIRED) && __IPHONE_OS_VERSION_MIN_REQUIRED >= 150000)
    if (@available(iOS 15, *)) {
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
        [loadedTracks release];
    } else {
#if !TARGET_OS_VISION
        NSArray *tracks = [mAsset tracksWithMediaType:AVMediaTypeVideo];
        handleTracks(tracks, filename);
#endif
    }
#else
    NSArray *tracks = [mAsset tracksWithMediaType:AVMediaTypeVideo];
    handleTracks(tracks, filename);
#endif
    [localpool drain];
}
''';

const _upstreamFixedSnippet = '''
// Available since iOS 15
#if TARGET_OS_VISION || (defined(__IPHONE_OS_VERSION_MIN_REQUIRED) && __IPHONE_OS_VERSION_MIN_REQUIRED >= 150000)
    if (@available(iOS 15, *)) {
        __block NSArray<AVAssetTrack *>* loadedTracks = nil;
        dispatch_semaphore_t loaded = dispatch_semaphore_create(0);
        [mAsset loadTracksWithMediaType:AVMediaTypeVideo completionHandler:^(NSArray<AVAssetTrack *>* tracks, NSError* err) {
            if (err == nil) {
                loadedTracks = [tracks retain];
            }
            dispatch_semaphore_signal(loaded);
        }];
        dispatch_semaphore_wait(loaded, DISPATCH_TIME_FOREVER);
        dispatch_release(loaded);
        handleTracks(loadedTracks, filename);
        [loadedTracks release];
    }
#endif
''';

String _cmakePath(FileSystemEntity entity) => entity.absolute.path.replaceAll(r'\', '/');

File _createAvFoundationFile(Directory root, String content) {
  final file = File('${root.path}/modules/videoio/src/cap_avfoundation.mm');
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(content);
  return file;
}

String _combinedOutput(ProcessResult result) => '${result.stdout}\n${result.stderr}';

void main() {
  final patchScript = File('${Directory.current.path}/src/cmake/patch_opencv_4x.cmake');
  final cmakeLists = File('${Directory.current.path}/src/CMakeLists.txt');

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('dartcv_patch_opencv_4x_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('patches OpenCV 4.13.0 cap_avfoundation.mm from working directory', () async {
    final avf = _createAvFoundationFile(tempDir, _brokenSnippet);

    final result = await Process.run(
      'cmake',
      ['-P', _cmakePath(patchScript)],
      workingDirectory: tempDir.path,
    );

    expect(result.exitCode, 0, reason: _combinedOutput(result));
    expect(_combinedOutput(result), contains('Patched OpenCV 4.x'));
    expect(avf.readAsStringSync(), _expectedPatchedSnippet);
  });

  test('is idempotent and preserves file mtime when already patched', () async {
    final avf = _createAvFoundationFile(tempDir, _brokenSnippet);

    final first = await Process.run(
      'cmake',
      ['-P', _cmakePath(patchScript)],
      workingDirectory: tempDir.path,
    );
    expect(first.exitCode, 0, reason: _combinedOutput(first));
    expect(avf.readAsStringSync(), _expectedPatchedSnippet);

    final oldTime = DateTime.fromMillisecondsSinceEpoch(1700000000000);
    avf.setLastModifiedSync(oldTime);
    final mtimeBefore = avf.lastModifiedSync();

    final second = await Process.run(
      'cmake',
      ['-P', _cmakePath(patchScript)],
      workingDirectory: tempDir.path,
    );
    expect(second.exitCode, 0, reason: _combinedOutput(second));
    expect(_combinedOutput(second), contains('already patched'));
    expect(avf.readAsStringSync(), _expectedPatchedSnippet);
    expect(avf.lastModifiedSync(), mtimeBefore);
  });

  test('normalizes CRLF input and writes LF output idempotently', () async {
    final crlfBroken = _brokenSnippet.replaceAll('\n', '\r\n');
    final avf = _createAvFoundationFile(tempDir, crlfBroken);

    final first = await Process.run(
      'cmake',
      ['-P', _cmakePath(patchScript)],
      workingDirectory: tempDir.path,
    );
    expect(first.exitCode, 0, reason: _combinedOutput(first));
    final patched = avf.readAsStringSync();
    expect(patched, isNot(contains('\r')));
    expect(patched, _expectedPatchedSnippet);

    final second = await Process.run(
      'cmake',
      ['-P', _cmakePath(patchScript)],
      workingDirectory: tempDir.path,
    );
    expect(second.exitCode, 0, reason: _combinedOutput(second));
    expect(_combinedOutput(second), contains('already patched'));
    expect(avf.readAsStringSync(), _expectedPatchedSnippet);
  });

  test('patches target specified via -DOPENCV_SOURCE_DIR from another directory', () async {
    final sourceDir = Directory('${tempDir.path}/opencv_src')..createSync();
    final otherDir = Directory('${tempDir.path}/other_cwd')..createSync();
    final avf = _createAvFoundationFile(sourceDir, _brokenSnippet);

    final result = await Process.run(
      'cmake',
      ['-DOPENCV_SOURCE_DIR=${_cmakePath(sourceDir)}', '-P', _cmakePath(patchScript)],
      workingDirectory: otherDir.path,
    );

    expect(result.exitCode, 0, reason: _combinedOutput(result));
    expect(avf.readAsStringSync(), _expectedPatchedSnippet);
  });

  test('leaves upstream-fixed variant untouched without warning', () async {
    final avf = _createAvFoundationFile(tempDir, _upstreamFixedSnippet);

    final result = await Process.run(
      'cmake',
      ['-P', _cmakePath(patchScript)],
      workingDirectory: tempDir.path,
    );

    expect(result.exitCode, 0, reason: _combinedOutput(result));
    expect(_combinedOutput(result), contains('already waits synchronously for video tracks'));
    expect(_combinedOutput(result), isNot(contains('CMake Warning')));
    expect(avf.readAsStringSync(), _upstreamFixedSnippet);
  });

  test('warns and leaves file untouched when snippet does not match', () async {
    const unexpected = '// unrelated content\n';
    final avf = _createAvFoundationFile(tempDir, unexpected);

    final result = await Process.run(
      'cmake',
      ['-P', _cmakePath(patchScript)],
      workingDirectory: tempDir.path,
    );

    expect(result.exitCode, 0, reason: _combinedOutput(result));
    expect(_combinedOutput(result), contains('CMake Warning'));
    expect(avf.readAsStringSync(), unexpected);
  });

  test('fails loudly when cap_avfoundation.mm is missing', () async {
    final result = await Process.run(
      'cmake',
      ['-P', _cmakePath(patchScript)],
      workingDirectory: tempDir.path,
    );

    expect(result.exitCode, isNot(0));
    expect(_combinedOutput(result), contains('cap_avfoundation.mm'));
  });

  test('src/CMakeLists.txt gates patch_opencv_4x.cmake strictly to OpenCV 4.x', () async {
    final cmakeContent = cmakeLists.readAsStringSync();
    expect(
      cmakeContent,
      contains('if(OPENCV_VERSION VERSION_GREATER_EQUAL "4.0" AND OPENCV_VERSION VERSION_LESS "5.0")'),
    );
    expect(
      cmakeContent,
      contains(
        r'PATCH_COMMAND "${CMAKE_COMMAND}" -P "${CMAKE_CURRENT_SOURCE_DIR}/cmake/patch_opencv_4x.cmake"',
      ),
    );

    final probeScript = File('${tempDir.path}/check_guard.cmake')
      ..writeAsStringSync(r'''
foreach(v IN ITEMS "3.4.20" "4.12.0" "4.13.0" "4.14.0" "4.x" "5.0.0-alpha" "5.0.0" "5.1.0" "5.x")
  if(v VERSION_GREATER_EQUAL "4.0" AND v VERSION_LESS "5.0")
    message(STATUS "${v}:MATCH")
  else()
    message(STATUS "${v}:SKIP")
  endif()
endforeach()
''');

    final result = await Process.run('cmake', ['-P', _cmakePath(probeScript)]);
    expect(result.exitCode, 0, reason: _combinedOutput(result));

    final output = _combinedOutput(result);
    for (final v in ['4.12.0', '4.13.0', '4.14.0', '4.x']) {
      expect(output, contains('$v:MATCH'));
    }
    for (final v in ['3.4.20', '5.0.0-alpha', '5.0.0', '5.1.0', '5.x']) {
      expect(output, contains('$v:SKIP'));
    }
  });

  test('FetchContent applies patch on first configure and stays idempotent on reconfigure', () async {
    final fakeSrc = Directory('${tempDir.path}/fake_opencv')..createSync();
    File('${fakeSrc.path}/CMakeLists.txt').writeAsStringSync('# fake opencv\n');
    _createAvFoundationFile(fakeSrc, _brokenSnippet);

    final tarball = File('${tempDir.path}/fake_opencv.tar.gz');
    final tarResult = await Process.run(
      'cmake',
      ['-E', 'tar', 'cfz', _cmakePath(tarball), 'fake_opencv'],
      workingDirectory: tempDir.path,
    );
    expect(tarResult.exitCode, 0, reason: _combinedOutput(tarResult));

    final projectDir = Directory('${tempDir.path}/project')..createSync();
    final buildDir = Directory('${tempDir.path}/build');
    File('${projectDir.path}/CMakeLists.txt').writeAsStringSync('''
cmake_minimum_required(VERSION 3.15)
project(test_fetchcontent_patch NONE)
if(CMAKE_VERSION VERSION_GREATER_EQUAL "3.24.0")
  cmake_policy(SET CMP0135 NEW)
endif()
include(FetchContent)
FetchContent_Declare(
  opencv
  URL "${_cmakePath(tarball)}"
  PATCH_COMMAND "\${CMAKE_COMMAND}" -P "${_cmakePath(patchScript)}"
)
FetchContent_MakeAvailable(opencv)
''');

    final firstConfig = await Process.run(
      'cmake',
      ['-S', _cmakePath(projectDir), '-B', _cmakePath(buildDir)],
    );
    expect(firstConfig.exitCode, 0, reason: _combinedOutput(firstConfig));

    final extracted = File('${buildDir.path}/_deps/opencv-src/modules/videoio/src/cap_avfoundation.mm');
    expect(extracted.existsSync(), isTrue);
    expect(extracted.readAsStringSync(), _expectedPatchedSnippet);

    final secondConfig = await Process.run(
      'cmake',
      ['-S', _cmakePath(projectDir), '-B', _cmakePath(buildDir)],
    );
    expect(secondConfig.exitCode, 0, reason: _combinedOutput(secondConfig));
    expect(extracted.readAsStringSync(), _expectedPatchedSnippet);
  });
}
