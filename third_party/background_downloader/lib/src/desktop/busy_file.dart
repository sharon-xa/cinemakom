// Cinemakom (patch AI, docs/DOWNLOADS.md §13.50): Windows refuses to rename,
// delete or open for writing a file that another program has open, and virus
// scanners, the search indexer and Explorer's thumbnails open each new video
// for a moment. Linux and Android don't refuse.

import 'dart:io';

// ERROR_ACCESS_DENIED (also a delete still pending), ERROR_SHARING_VIOLATION,
// ERROR_LOCK_VIOLATION
const _busyCodes = {5, 32, 33};

/// Runs [action] again while Windows says its file is busy, for up to
/// [limit]; then, and on any other error or platform, the error is thrown.
Future<T> whileBusy<T>(
  Future<T> Function() action, {
  Duration limit = const Duration(seconds: 30),
}) async {
  final watch = Stopwatch()..start();
  var wait = const Duration(milliseconds: 50);
  while (true) {
    try {
      return await action();
    } on FileSystemException catch (e) {
      if (!Platform.isWindows ||
          !_busyCodes.contains(e.osError?.errorCode) ||
          watch.elapsed >= limit) {
        rethrow;
      }
    }
    await Future<void>.delayed(wait);
    if (wait < const Duration(seconds: 1)) wait *= 2;
  }
}
