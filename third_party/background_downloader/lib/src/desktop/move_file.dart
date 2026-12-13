// Cinemakom (patch AL, docs/DOWNLOADS.md §13.56)

import 'dart:io';

import 'busy_file.dart';

/// Moves [from] to [to], replacing a file there. On one drive it's a rename:
/// at once, with no room needed for a second copy. Between two drives (or
/// when another program holds the file) it's copied; [from] then stays, for
/// the caller to delete.
///
/// A copy that fails leaves nothing at [to].
Future<void> moveIntoPlace(File from, String to) async {
  try {
    await whileBusy(() => from.rename(to), limit: const Duration(seconds: 5));
    return;
  } on FileSystemException {
    // Copied instead
  }
  try {
    await from.copy(to);
  } on FileSystemException {
    try {
      await File(to).delete();
    } on FileSystemException {
      // Not there
    }
    rethrow;
  }
}
