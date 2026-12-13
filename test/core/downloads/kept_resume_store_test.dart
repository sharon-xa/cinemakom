import 'dart:io';

import 'package:cinemakom/core/downloads/kept_resume_store.dart';
import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/data/repositories/download_url_refresh.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../helpers/app_harness.dart' show fixtureApi;
import '../../repositories/fake_api_client.dart';

void main() {
  late Directory dir;
  late String storePath;
  // Its own test's path: a write still pending when the test ends asks for it
  // late, and would empty the next test's file.
  KeptResumeStore store() {
    final path = storePath;
    return KeptResumeStore(() async => path);
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('kept');
    storePath = p.join(dir.path, 'kept.json');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  File partial(String name, int bytes) =>
      File(p.join(dir.path, name))..writeAsBytesSync(List.filled(bytes, 1));

  group('KeptResumeStore (resume data past a final failure)', () {
    test('keeps what a whole partial file can continue from, across a '
        'restart of the app', () async {
      final file = partial('t1', 100);
      final a = store();
      await a.keep(
        'm1',
        {'data': file.path},
        tempPath: file.path,
        startByte: 100,
      );
      await a.flush();

      final b = store();
      expect(await b.usable('m1'), {'data': file.path});
      expect(await b.tempPaths({'m1'}), {
        'm1': [file.path],
      });
    });

    test(
      'refuses or forgets a partial file that is gone or too short',
      () async {
        final short = partial('t2', 10);
        final s = store();
        await s.keep('m2', {}, tempPath: short.path, startByte: 50);
        expect(await s.usable('m2'), isNull);

        final file = partial('t3', 100);
        await s.keep('m3', {}, tempPath: file.path, startByte: 100);
        file.deleteSync();
        expect(await s.usable('m3'), isNull);
        expect(await s.tempPaths({'m3'}), isEmpty);
      },
    );

    test('forgets tasks whose download is gone', () async {
      final file = partial('t4', 5);
      final s = store();
      await s.keep('old', {}, tempPath: file.path, startByte: 5);
      expect(await s.tempPaths({'other'}), isEmpty);
      expect(await s.usable('old'), isNull);
    });

    // docs/DOWNLOADS.md §13.12: a download in ranges.
    test('a download in ranges keeps its chunk list and each chunk whose '
        'file holds its bytes, across a restart of the app', () async {
      final c1 = partial('c1', 100);
      final c2 = partial('c2', 10);
      final a = store();
      await a.keepRanges(
        'm5',
        {'data': '[chunks]'},
        parts: [
          (
            taskId: 'k1',
            resume: {'data': c1.path},
            tempPath: c1.path,
            startByte: 100,
          ),
          // Shorter than its resume data says: that chunk starts over.
          (
            taskId: 'k2',
            resume: {'data': c2.path},
            tempPath: c2.path,
            startByte: 50,
          ),
          // Nothing downloaded yet: nothing to keep.
          (taskId: 'k3', resume: {}, tempPath: c1.path, startByte: 0),
        ],
      );
      await a.flush();

      final b = store();
      expect(await b.usable('m5'), {'data': '[chunks]'});
      expect(await b.usableParts('m5'), {
        'k1': {'data': c1.path},
      });
      expect(await b.tempPaths({'m5'}), {
        'm5': [c1.path],
      });
    });

    test('a download in ranges stays usable with no part left (every chunk '
        'starts its range over), and a gone part drops out', () async {
      final c1 = partial('c4', 100);
      final s = store();
      await s.keepRanges(
        'm6',
        {'data': '[chunks]'},
        parts: [(taskId: 'k1', resume: {}, tempPath: c1.path, startByte: 100)],
      );
      c1.deleteSync();
      expect(await s.usable('m6'), {'data': '[chunks]'});
      expect(await s.usableParts('m6'), isEmpty);
      expect(await s.tempPaths({'m6'}), isEmpty);
      await s.remove('m6');
      expect(await s.usable('m6'), isNull);
    });

    test('another program has the store open for a moment (Windows refuses '
        'the rename): still written', () async {
      final c1 = partial('busy', 100);
      final a = store();
      await a.keep('b1', {'data': 1}, tempPath: c1.path, startByte: 100);
      await a.flush();
      final open = File(storePath).openSync();
      await a.keep('b2', {'data': 2}, tempPath: c1.path, startByte: 100);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      open.closeSync();
      await a.flush();
      expect(await store().usable('b2'), {'data': 2});
    });

    test('a corrupt store file is an empty store', () async {
      File(storePath).writeAsStringSync('{not json');
      expect(await store().usable('x'), isNull);
    });
  });

  group('download URL refresh', () {
    test('reads the signed expiry', () {
      expect(
        signedUrlExpiry(
          'https://cdn/v.mp4?AWSAccessKeyId=a&Expires=1795000000',
        ),
        DateTime.fromMillisecondsSinceEpoch(1795000000 * 1000, isUtc: true),
      );
      expect(signedUrlExpiry('https://cdn/v.mp4'), isNull);
    });

    test(
      'fetches a fresh URL in the same quality, none when it is gone',
      () async {
        final api = fixtureApi();
        final url = await freshDownloadUrl('3119279', '720p', api: api);
        expect(url, isNotNull);
        expect(
          api.requests.single.path,
          startsWith(ApiEndpoints.streams('3119279').path),
        );
        expect(await freshDownloadUrl('3119279', '2160p', api: api), isNull);
      },
    );

    test('throws when the API is unreachable (the old URL stays)', () async {
      final api = FakeApiClient([
        FakeApiClient.path('transcoddedFiles', offline),
      ]);
      expect(freshDownloadUrl('1', '720p', api: api), throwsA(anything));
    });
  });
}
