// Copyright (c) 2026, Rainyl. All rights reserved. Use of this source code is governed by a
// Apache 2.0 license that can be found in the LICENSE file.

// Lint-style guard for #482: walks lib/src and fails on unfreed `toNativeUtf8()` or
// `calloc<T>()` / `malloc<T>()` allocations inside hand-written bindings.

@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

/// Opt-out marker for a line whose allocation is intentionally transferred or
/// freed elsewhere, e.g. `// alloc-ok: caller frees returned pointer`.
const allocOkMarker = 'alloc-ok:';

final _toNativeUtf8Pattern = RegExp(r'toNativeUtf8\(([^)]*)\)');
final _callocPattern = RegExp(r'\b(?:final|var)\s+(\w+)\s*=\s*(?:calloc|malloc)<[^>]+>\([^)]*\)');
final _assignVarPattern = RegExp(r'(?:final|var|ffi\.Pointer<[^>]+>)\s+(\w+)\s*=');

String _stripStringsAndComments(String source) {
  final chars = source.split('');
  final n = source.length;
  var i = 0;

  while (i < n) {
    if (i + 1 < n && source[i] == '/' && source[i + 1] == '/') {
      while (i < n && source[i] != '\n') {
        chars[i] = ' ';
        i++;
      }
      continue;
    }
    if (i + 1 < n && source[i] == '/' && source[i + 1] == '*') {
      chars[i] = ' ';
      chars[i + 1] = ' ';
      i += 2;
      while (i + 1 < n && !(source[i] == '*' && source[i + 1] == '/')) {
        if (source[i] != '\n') chars[i] = ' ';
        i++;
      }
      if (i + 1 < n) {
        chars[i] = ' ';
        chars[i + 1] = ' ';
        i += 2;
      }
      continue;
    }

    final isRaw = source[i] == 'r' && i + 1 < n && (source[i + 1] == "'" || source[i + 1] == '"');
    final quoteStart = isRaw ? i + 1 : i;
    if (source[quoteStart] == "'" || source[quoteStart] == '"') {
      final q = source[quoteStart];
      final isTriple = quoteStart + 2 < n && source[quoteStart + 1] == q && source[quoteStart + 2] == q;
      if (isRaw) chars[i] = ' ';
      i = quoteStart;
      final delimLen = isTriple ? 3 : 1;
      for (var k = 0; k < delimLen; k++) {
        chars[i + k] = ' ';
      }
      i += delimLen;
      while (i < n) {
        if (isTriple) {
          if (i + 2 < n && source[i] == q && source[i + 1] == q && source[i + 2] == q) {
            chars[i] = ' ';
            chars[i + 1] = ' ';
            chars[i + 2] = ' ';
            i += 3;
            break;
          }
        } else {
          if (source[i] == q || source[i] == '\n') {
            if (source[i] == q) {
              chars[i] = ' ';
              i++;
            }
            break;
          }
        }
        if (!isRaw && source[i] == r'\' && i + 1 < n) {
          if (source[i] != '\n') chars[i] = ' ';
          if (source[i + 1] != '\n') chars[i + 1] = ' ';
          i += 2;
          continue;
        }
        if (source[i] != '\n') chars[i] = ' ';
        i++;
      }
      continue;
    }
    i++;
  }

  return chars.join();
}

(int openPos, int closePos) _findEnclosingBlock(String clean, int pos) {
  var depth = 0;
  var openPos = 0;
  for (var i = pos; i >= 0; i--) {
    final c = clean[i];
    if (c == '}') {
      depth++;
    } else if (c == '{') {
      if (depth == 0) {
        openPos = i;
        break;
      }
      depth--;
    }
  }
  depth = 0;
  for (var i = openPos; i < clean.length; i++) {
    final c = clean[i];
    if (c == '{') {
      depth++;
    } else if (c == '}') {
      depth--;
      if (depth == 0) return (openPos, i);
    }
  }
  return (openPos, clean.length - 1);
}

List<String> findNativeAllocLeaks(String source, {String path = '<input>'}) {
  final clean = _stripStringsAndComments(source);
  final leaks = <String>[];

  for (final match in _toNativeUtf8Pattern.allMatches(clean)) {
    final args = match.group(1) ?? '';
    if (args.contains('allocator:')) continue;

    final pos = match.start;
    final lineStart = source.lastIndexOf('\n', pos) + 1;
    var lineEnd = source.indexOf('\n', pos);
    if (lineEnd == -1) lineEnd = source.length;
    final line = source.substring(lineStart, lineEnd);
    if (line.trimLeft().startsWith('//') || line.contains(allocOkMarker)) continue;

    final lineNo = '\n'.allMatches(source.substring(0, pos)).length + 1;
    final (_, closePos) = _findEnclosingBlock(clean, pos);
    final body = clean.substring(lineStart, closePos + 1);

    final varMatch = _assignVarPattern.firstMatch(line);
    if (varMatch == null) {
      leaks.add('  $path:$lineNo: inline toNativeUtf8() is never freed: ${line.trim()}');
      continue;
    }
    final varName = varMatch.group(1)!;
    final freePattern = RegExp(r'\b(?:calloc|malloc)\.free\(\s*' + RegExp.escape(varName) + r'\b');
    if (!freePattern.hasMatch(body)) {
      leaks.add('  $path:$lineNo: $varName (toNativeUtf8) is never freed: ${line.trim()}');
    }
  }

  for (final match in _callocPattern.allMatches(clean)) {
    final pos = match.start;
    final lineStart = source.lastIndexOf('\n', pos) + 1;
    var lineEnd = source.indexOf('\n', pos);
    if (lineEnd == -1) lineEnd = source.length;
    final line = source.substring(lineStart, lineEnd);
    if (line.trimLeft().startsWith('//') || line.contains(allocOkMarker)) continue;

    final varName = match.group(1)!;
    final escaped = RegExp.escape(varName);
    final lineNo = '\n'.allMatches(source.substring(0, pos)).length + 1;
    final (openPos, closePos) = _findEnclosingBlock(clean, pos);
    final body = clean.substring(lineStart, closePos + 1);

    final hasFree = RegExp(r'\b(?:calloc|malloc)\.free\(\s*' + escaped + r'\b').hasMatch(body);
    final hasOwnershipTransfer =
        RegExp(r'(?:fromPointer|\._)\(\s*' + escaped + r'\b').hasMatch(body) ||
        body.contains('finalizer.attach(') ||
        RegExp(r'return\s+[A-Z]\w*(?:\.\w+)?\(\s*' + escaped + r'\b').hasMatch(body);

    final sigStart = (openPos - 200).clamp(0, openPos);
    final signature = clean.substring(sigStart, openPos);
    final returnsPointer =
        signature.contains('ffi.Pointer<') && RegExp(r'return\s+' + escaped + r'\s*;').hasMatch(body);

    if (!hasFree && !hasOwnershipTransfer && !returnsPointer) {
      leaks.add('  $path:$lineNo: $varName (calloc/malloc) is never freed or transferred: ${line.trim()}');
    }
  }

  return leaks;
}

void main() {
  test('lib/src frees all temporary toNativeUtf8() and calloc/malloc allocations', () {
    final root = Directory('lib/src');
    expect(
      root.existsSync(),
      isTrue,
      reason: 'run `dart test` from packages/dartcv, see ${Directory.current.path}',
    );

    final offenders = <String>[];
    for (final file in root.listSync(recursive: true).whereType<File>()) {
      final path = file.path.replaceAll(r'\', '/');
      if (!path.endsWith('.dart') || path.startsWith('lib/src/g/') || path.startsWith('lib/src/web/')) {
        continue;
      }
      offenders.addAll(findNativeAllocLeaks(file.readAsStringSync(), path: path));
    }

    expect(
      offenders,
      isEmpty,
      reason:
          '''
Found ${offenders.length} potentially unfreed native allocation(s) in lib/src (#482).
Free temporary allocations in `try / finally` (or use `allocator: arena`), transfer
ownership via `fromPointer(...)`, or mark intentional exceptions with `// $allocOkMarker <reason>`.

${offenders.join('\n')}
''',
    );
  });

  test('findNativeAllocLeaks flags leaks and accepts safe patterns', () {
    const leakyUtf8 = '''
void f(String s) {
  final p = s.toNativeUtf8().cast<ffi.Char>();
  callNative(p);
}
''';
    expect(findNativeAllocLeaks(leakyUtf8), hasLength(1));

    const inlineUtf8 = '''
void f(String s) {
  callNative(s.toNativeUtf8().cast<ffi.Char>());
}
''';
    expect(findNativeAllocLeaks(inlineUtf8), hasLength(1));

    const leakyCallocInt = '''
int f() {
  final p = calloc<ffi.Int>();
  callNative(p);
  return p.value;
}
''';
    expect(findNativeAllocLeaks(leakyCallocInt), hasLength(1));

    const leakyCallocScalar = '''
Scalar f() {
  final mean = calloc<cvg.Scalar>();
  final sd = calloc<cvg.Scalar>();
  callNative(mean, sd);
  return Scalar.fromPointer(sd);
}
''';
    expect(findNativeAllocLeaks(leakyCallocScalar), hasLength(1));

    const safePatterns = '''
int freedInFinally(String s) {
  final textPtr = s.toNativeUtf8().cast<ffi.Char>();
  final p = calloc<ffi.Int>();
  try {
    callNative(textPtr, p);
    return p.value;
  } finally {
    calloc.free(p);
    calloc.free(textPtr);
  }
}

void usesArena(String s) {
  using((arena) {
    final textPtr = s.toNativeUtf8(allocator: arena);
    callNative(textPtr);
  });
}

Size transfersOwnership() {
  final p = calloc<cvg.CvSize>();
  callNative(p);
  return Size.fromPointer(p);
}

static ffi.Pointer<cml.MlParamGrid> allocateNative(int len) {
  final p = calloc<cml.MlParamGrid>(len);
  return p;
}

void optedOut(String s) {
  final p = s.toNativeUtf8(); // alloc-ok: transferred to native owner
  final b = calloc<ffi.Int>(); // alloc-ok: transferred to native owner
  register(p, b);
}
''';
    expect(findNativeAllocLeaks(safePatterns), isEmpty);
  });
}
