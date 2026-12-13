// Cinemakom (patch AH, docs/DOWNLOADS.md §13.49): a leading dot hides a
// download's range files (`.<name>.<n>.chunk<.ext>`) on Linux, not on
// Windows, where they showed in Explorer beside the finished videos.

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

typedef _GetC = Uint32 Function(Pointer<Utf16> path);
typedef _Get = int Function(Pointer<Utf16> path);
typedef _SetC = Int32 Function(Pointer<Utf16> path, Uint32 attributes);
typedef _Set = int Function(Pointer<Utf16> path, int attributes);

const _hidden = 0x2; // FILE_ATTRIBUTE_HIDDEN
const _invalid = 0xFFFFFFFF; // INVALID_FILE_ATTRIBUTES

/// Sets or clears Windows' hidden attribute on the file at [path], keeping
/// its other attributes. True when the file is as asked; never throws. Does
/// nothing elsewhere.
bool setHiddenOnWindows(String path, bool hidden) {
  if (!Platform.isWindows) return true;
  try {
    final kernel32 = DynamicLibrary.open('kernel32.dll');
    final get = kernel32.lookupFunction<_GetC, _Get>('GetFileAttributesW');
    final set = kernel32.lookupFunction<_SetC, _Set>('SetFileAttributesW');
    final name = longWindowsPath(path).toNativeUtf16();
    try {
      final now = get(name);
      if (now == _invalid) return false;
      final wanted = hidden ? now | _hidden : now & ~_hidden;
      return wanted == now || set(name, wanted) != 0;
    } finally {
      calloc.free(name);
    }
  } on Object {
    return false;
  }
}

/// [path] in the form that isn't limited to 260 characters (`\\?\`): a long
/// title's folder and file name can pass that, and Dart's own file calls
/// cope with it, so a file it made must never be one we can't unhide.
String longWindowsPath(String path) {
  final full = p.windows.normalize(p.windows.absolute(path));
  if (full.startsWith(r'\\?\')) return full;
  if (full.startsWith(r'\\')) return r'\\?\UNC\' + full.substring(2);
  return r'\\?\' + full;
}
