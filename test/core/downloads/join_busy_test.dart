// The join of a download's ranges while another program has one of its files
// open (docs/DOWNLOADS.md §13.50, patch AI). Windows refuses to rename or
// delete such a file; a virus scanner, the search indexer or Explorer's
// thumbnails open each new video. Dart opens files the same way they may
// (no FILE_SHARE_DELETE), so a file open here is busy there.
// ignore_for_file: implementation_imports
import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:background_downloader/src/desktop/move_file.dart';
import 'package:background_downloader/src/desktop/parallel_download_isolate.dart'
    as engine;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late List<File> parts;
  late File video;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('cinemakom-join');
    engine.parentTask = ParallelDownloadTask(
      url: 'http://127.0.0.1/v.mp4',
      filename: 'v.mp4',
      baseDirectory: BaseDirectory.root,
      directory: dir.path,
      chunks: 4,
    );
    engine.chunks = [
      for (var i = 0; i < 4; i++)
        Chunk(
          parentTask: engine.parentTask,
          url: 'http://127.0.0.1/v.mp4',
          filename: '.v.mp4.${i + 1}.chunk.mp4',
          fromByte: i * 3,
          toByte: i * 3 + 2,
        ),
    ];
    parts = [for (final c in engine.chunks) File(await c.task.filePath())];
    for (final (i, f) in parts.indexed) {
      f.writeAsStringSync('${i + 1}' * 3);
    }
    video = File(p.join(dir.path, 'v.mp4'));
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> joinsWhile(File busy, Duration held) async {
    final open = busy.openSync();
    final timer = Timer(held, open.closeSync);
    final status = await engine.stitchChunks();
    if (timer.isActive) {
      timer.cancel();
      open.closeSync();
    }
    expect(status, TaskStatus.complete);
    expect(video.readAsStringSync(), '111222333444');
  }

  test('nothing busy', () async {
    expect(await engine.stitchChunks(), TaskStatus.complete);
    expect(video.readAsStringSync(), '111222333444');
    expect(dir.listSync(), hasLength(1));
  });

  test('the first range, for a moment: renamed once it is free', () async {
    await joinsWhile(parts.first, const Duration(seconds: 1));
    expect(dir.listSync(), hasLength(1));
  });

  test('another range, for a moment: deleted once it is free', () async {
    await joinsWhile(parts[2], const Duration(seconds: 1));
    expect(dir.listSync(), hasLength(1));
  });

  test('an old video of that name, for a moment', () async {
    video.writeAsStringSync('old');
    await joinsWhile(video, const Duration(seconds: 1));
  });

  test('the first range, for longer than the join waits: copied', () async {
    await joinsWhile(parts.first, const Duration(minutes: 1));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('a range that stays open never fails the join', () async {
    await joinsWhile(parts[1], const Duration(minutes: 1));
  });

  // docs/DOWNLOADS.md §13.56, patch AL: a join the full disk stopped
  group('a join that stopped goes on from there:', () {
    Future<void> joins() async {
      expect(await engine.stitchChunks(), TaskStatus.complete);
      expect(video.readAsStringSync(), '111222333444');
      expect(dir.listSync(), hasLength(1));
    }

    test('partway through a range', () async {
      parts[0].writeAsStringSync('11122233');
      parts[1].deleteSync();
      await joins();
    });

    test('a range is in, but its file was not deleted', () async {
      parts[0].writeAsStringSync('111222');
      await joins();
    });

    test('every range is in, only the name is missing', () async {
      parts[0].writeAsStringSync('111222333444');
      for (final f in parts.skip(1)) {
        f.deleteSync();
      }
      await joins();
    });
  });

  test('a join that fails deletes no range', () async {
    parts[3].deleteSync();
    expect(await engine.stitchChunks(), TaskStatus.failed);
    expect(video.existsSync(), isFalse);
    expect(parts[0].readAsStringSync(), '111222333');
    parts[3].writeAsStringSync('444'); // downloaded again
    expect(await engine.stitchChunks(), TaskStatus.complete);
    expect(video.readAsStringSync(), '111222333444');
  });

  test('moving into place replaces what is there', () async {
    video.writeAsStringSync('old');
    await moveIntoPlace(parts[0], video.path);
    expect(video.readAsStringSync(), '111');
    expect(parts[0].existsSync(), isFalse);
  });
}
