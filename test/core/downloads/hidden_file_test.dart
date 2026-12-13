// Range files hidden on Windows (docs/DOWNLOADS.md §13.49, patch AH).
// ignore_for_file: implementation_imports
import 'dart:io';

import 'package:background_downloader/src/desktop/hidden_file.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Future<bool> _hidden(String path) async {
  final out = await Process.run('attrib', [path]);
  return '${out.stdout}'
      .split(RegExp('[A-Z]:', caseSensitive: false))
      .first
      .contains('H');
}

void main() {
  test('long paths get the form without a 260 character limit', () {
    expect(longWindowsPath(r'C:\Videos\a b.mp4'), r'\\?\C:\Videos\a b.mp4');
    expect(longWindowsPath('C:/Videos/x/../a.mp4'), r'\\?\C:\Videos\a.mp4');
    expect(longWindowsPath(r'\\nas\films\a.mp4'), r'\\?\UNC\nas\films\a.mp4');
    expect(longWindowsPath(r'\\?\C:\a.mp4'), r'\\?\C:\a.mp4');
  }, skip: !Platform.isWindows);

  group('on Windows', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('cinemakom-hidden'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('what the engine relies on: a copy and a rename keep the attribute, '
        'and a shown file stays shown', () async {
      final temp = File(p.join(dir.path, 'temp'))..writeAsStringSync('one');
      final chunk = File(p.join(dir.path, '.v.mp4.1.chunk.mp4'));
      expect(await _hidden(temp.path), isFalse);
      expect(setHiddenOnWindows(temp.path, true), isTrue);
      temp.copySync(chunk.path);
      expect(await _hidden(chunk.path), isTrue);

      // The join: appended to while hidden, shown, renamed
      final out = chunk.openWrite(mode: FileMode.append)..write('two');
      await out.close();
      expect(chunk.readAsStringSync(), 'onetwo');
      expect(setHiddenOnWindows(chunk.path, false), isTrue);
      final video = p.join(dir.path, 'v.mp4');
      await chunk.rename(video);
      expect(await _hidden(video), isFalse);
      expect(File(video).readAsStringSync(), 'onetwo');
    });

    test('a path over 260 characters, with Arabic, hides and shows', () async {
      final deep = Directory(p.join(dir.path, 'ف' * 120, 'x' * 120))
        ..createSync(recursive: true);
      final file = File(p.join(deep.path, '.film.mp4.1.chunk.mp4'))
        ..writeAsStringSync('x');
      expect(file.path.length, greaterThan(260));
      expect(setHiddenOnWindows(file.path, true), isTrue);
      // A hidden file refuses to be started over: proof it is hidden
      expect(
        () => file.openSync(mode: FileMode.write).closeSync(),
        throwsA(isA<FileSystemException>()),
      );
      expect(setHiddenOnWindows(file.path, false), isTrue);
      file.openSync(mode: FileMode.write).closeSync();
    });

    test('a missing file is false, never a throw', () {
      expect(setHiddenOnWindows(p.join(dir.path, 'no'), true), isFalse);
    });
  }, skip: !Platform.isWindows);
}
