// The finished-file check (docs/DOWNLOADS.md §13 rule 12, docs/API.md §3
// "The ETag is a checksum"), on real files. The expected checksums were
// worked out by another implementation (Python's hashlib) over the same
// bytes, so this isn't the code checking itself.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cinemakom/core/downloads/file_check.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// The same bytes as the Python that made the vectors:
/// `(i * 31 + (i >> 8)) & 0xff`.
Uint8List data(int n) {
  final b = Uint8List(n);
  for (var i = 0; i < n; i++) {
    b[i] = (i * 31 + (i >> 8)) & 0xff;
  }
  return b;
}

const mib = 1 << 20;

// 3 MiB + 12,345 bytes.
const smallLength = 3158073;
const smallMd5 = '90e57e4733d11becbd0993a4e2bdae12';
const smallMd5b64 = 'kOV+RzPRG+y9CZOk4r2uEg==';
const smallParts1MiB = '23236b5fe94bddd1b5381f4bf3e4d462-4';
const smallOnePart = '9a140a192179f324032cf7885999cf97-1';

// 70 MiB + 7 bytes: three 32 MiB parts, the CDN's own part size.
const bigLength = 73400327;
const bigMd5 = '00e5107cfceb694277d5e89492bcb25a';
const bigParts32MiB = 'ae1c72af5ad277d59db10c1ada06f633-3';

// Exactly two 1 MiB parts: no empty third part.
const exactParts1MiB = 'fcb0eafcf1c3a66e3877444b0a302457-2';

/// The eight kinds of damage the survey tried on real files (API.md §3).
final damages = <String, Uint8List Function(Uint8List)>{
  'one bit in the first byte': (b) => Uint8List.fromList(b)..[0] ^= 1,
  'one bit in the middle byte': (b) =>
      Uint8List.fromList(b)..[b.length ~/ 2] ^= 1,
  'one bit in the last byte': (b) => Uint8List.fromList(b)..[b.length - 1] ^= 1,
  '1 MiB of zeros in the middle': (b) =>
      Uint8List.fromList(b)
        ..fillRange(b.length ~/ 2 - mib ~/ 2, b.length ~/ 2 + mib ~/ 2, 0),
  'zeros over the last 1 MiB': (b) =>
      Uint8List.fromList(b)..fillRange(b.length - mib, b.length, 0),
  '1 byte short': (b) => Uint8List.sublistView(b, 0, b.length - 1),
  '1 MiB short': (b) => Uint8List.sublistView(b, 0, b.length - mib),
  '1 byte too long': (b) => Uint8List.fromList([...b, 0]),
};

void main() {
  late Directory dir;
  final small = data(smallLength);

  setUpAll(() => dir = Directory.systemTemp.createTempSync('file-check'));
  tearDownAll(() => dir.deleteSync(recursive: true));

  var n = 0;
  String write(List<int> bytes) {
    final f = File(p.join(dir.path, 'f${n++}.mp4'))..writeAsBytesSync(bytes);
    return f.path;
  }

  Future<FileCheckResult> check(
    String path, {
    int? size,
    String? etag,
    String? md5b64,
    List<int> parts = cdnPartSizes,
  }) => checkFileNow(
    path,
    size: size,
    etag: etag,
    md5b64: md5b64,
    partSizes: parts,
  );

  // The four kinds of ETag, each as the server sends it (quotes included).
  final kinds = <String, Future<FileCheckResult> Function(String, int?)>{
    'single part (ETag = MD5)': (f, size) =>
        check(f, size: size, etag: '"$smallMd5"'),
    'multipart with md5chksum': (f, size) => check(
      f,
      size: size,
      etag: '"$smallParts1MiB"',
      md5b64: smallMd5b64,
      parts: const [mib],
    ),
    'multipart, the part size its -N fits': (f, size) =>
        check(f, size: size, etag: '"$smallParts1MiB"', parts: const [mib]),
    'multipart of one 1 GiB part': (f, size) =>
        check(f, size: size, etag: '"$smallOnePart"'),
  };

  group('a good file passes', () {
    for (final MapEntry(key: kind, value: run) in kinds.entries) {
      test(kind, () async {
        final r = await run(write(small), smallLength);
        expect(r.outcome, FileCheckOutcome.verified, reason: '$r');
      });
    }

    test('three 32 MiB parts, the CDN\'s own size', () async {
      final r = await check(
        write(data(bigLength)),
        size: bigLength,
        etag: '"$bigParts32MiB"',
      );
      expect(r.outcome, FileCheckOutcome.verified, reason: '$r');
      expect(r.how, 'parts 32 MiB x 3');
    });

    test('the same file by its whole MD5', () async {
      final r = await check(
        write(data(bigLength)),
        size: bigLength,
        etag: '"$bigMd5"',
      );
      expect(r.outcome, FileCheckOutcome.verified);
    });

    test('a file that ends on a part boundary', () async {
      final r = await check(
        write(data(2 * mib)),
        size: 2 * mib,
        etag: '"$exactParts1MiB"',
        parts: const [mib],
      );
      expect(r.outcome, FileCheckOutcome.verified, reason: '$r');
    });

    test('the other part size never counts against a file', () async {
      // A 4-part ETag fits 1 MiB parts and not 1 GiB ones: only 1 MiB is
      // tried.
      final r = await check(
        write(small),
        size: smallLength,
        etag: '"$smallParts1MiB"',
        parts: const [mib, 1 << 30],
      );
      expect(r.outcome, FileCheckOutcome.verified, reason: '$r');
      expect(r.how, 'parts 1 MiB x 4');
    });
  });

  group('a damaged file fails', () {
    for (final MapEntry(key: kind, value: run) in kinds.entries) {
      for (final MapEntry(key: damage, value: harm) in damages.entries) {
        test('$kind: $damage', () async {
          final f = write(harm(small));
          final withSize = await run(f, smallLength);
          expect(
            withSize.outcome,
            FileCheckOutcome.damaged,
            reason: '$withSize',
          );
          // The checksum alone catches it too, the size not known. Except
          // when the damage leaves a length the ETag's part count fits with
          // no part size: that can't be told from the CDN using a new part
          // size, so it's unverifiable (never a good file deleted), and only
          // the size check, above, catches it.
          final noSize = await run(f, null);
          final partsOnly = kind == 'multipart, the part size its -N fits';
          expect(
            noSize.outcome,
            partsOnly && damage == '1 MiB short'
                ? FileCheckOutcome.unverifiable
                : FileCheckOutcome.damaged,
            reason: '$noSize',
          );
        });
      }
    }

    test('three 32 MiB parts: one bit in the second part', () async {
      final b = data(bigLength)..[40 * mib] ^= 0x80;
      final r = await check(
        write(b),
        size: bigLength,
        etag: '"$bigParts32MiB"',
      );
      expect(r.outcome, FileCheckOutcome.damaged);
    });

    test('a wrong size field never fails a file its checksum passes', () async {
      final r = await check(
        write(small),
        size: smallLength + 1,
        etag: '"$smallMd5"',
      );
      expect(r.outcome, FileCheckOutcome.verified);
      expect(r.how, contains('the size field said'));
    });

    test('no file at all', () async {
      final r = await check(
        p.join(dir.path, 'none.mp4'),
        size: 5,
        etag: '"$smallMd5"',
      );
      expect(r.outcome, FileCheckOutcome.damaged);
    });
  });

  group('nothing to check against: unverifiable, never damaged', () {
    test('no ETag', () async {
      final r = await check(write(small), size: smallLength);
      expect(r.outcome, FileCheckOutcome.unverifiable);
    });

    test('an ETag of another form', () async {
      for (final etag in ['"abc"', '"${smallMd5}x"', 'W/"12-34"', '""']) {
        final r = await check(write(small), size: smallLength, etag: etag);
        expect(r.outcome, FileCheckOutcome.unverifiable, reason: etag);
      }
    });

    test('a part count no part size fits', () async {
      // 9 parts of a 3 MB file: neither 32 MiB nor 1 GiB.
      final r = await check(
        write(small),
        size: smallLength,
        etag: '"${smallParts1MiB.split('-').first}-9"',
      );
      expect(r.outcome, FileCheckOutcome.unverifiable);
    });

    test('md5chksum still checks a file whose ETag fits nothing', () async {
      final r = await check(
        write(small),
        size: smallLength,
        etag: '"${smallParts1MiB.split('-').first}-9"',
        md5b64: smallMd5b64,
      );
      expect(r.outcome, FileCheckOutcome.verified);
    });

    test('the size is still checked', () async {
      final r = await check(write(small), size: 7);
      expect(r.outcome, FileCheckOutcome.damaged);
    });
  });

  group('on its own isolate', () {
    test('gives the same answer, with progress', () async {
      final f = write(data(bigLength));
      final seen = <double>[];
      final r = await FileCheck.start(
        f,
        size: bigLength,
        etag: '"$bigParts32MiB"',
        onProgress: seen.add,
      ).result;
      expect(r.outcome, FileCheckOutcome.verified);
      expect(seen, isNotEmpty);
      expect(seen.last, lessThanOrEqualTo(1));
    });

    test('part MD5s go there, and what it read comes back', () async {
      final f = write(small);
      String part(int k) => md5
          .convert(
            Uint8List.sublistView(
              small,
              k * mib,
              ((k + 1) * mib).clamp(0, small.length),
            ),
          )
          .toString();
      final r = await FileCheck.start(
        f,
        size: smallLength,
        etag: '"$smallParts1MiB"',
        known: KnownParts(mib, smallLength, {0: part(0), 1: part(1)}),
      ).result;
      expect(r.outcome, FileCheckOutcome.verified);
      expect(r.how, 'parts 1 MiB x 4, 2 hashed while downloading');
      expect(r.read, smallLength - 2 * mib);
    });

    test('a damaged file is damaged there too', () async {
      final f = write(damages['one bit in the last byte']!(small));
      final r = await FileCheck.start(
        f,
        size: smallLength,
        etag: '"$smallMd5"',
      ).result;
      expect(r.outcome, FileCheckOutcome.damaged);
    });

    // Windows can't delete an open file: once cancel completes, the check
    // has closed it (an isolate killed outright never would).
    test('cancel stops it: no answer, and the file can go', () async {
      final f = write(data(bigLength));
      final check = FileCheck.start(f, size: bigLength, etag: '"$bigMd5"');
      var answered = false;
      unawaited(check.result.then((_) => answered = true));
      await check.cancel();
      File(f).deleteSync();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(answered, isFalse);
    });

    test('cancel in the middle of reading closes the file', () async {
      final f = write(data(bigLength));
      final reading = Completer<void>();
      final check = FileCheck.start(
        f,
        size: bigLength,
        etag: '"$bigMd5"',
        onProgress: (_) {
          if (!reading.isCompleted) reading.complete();
        },
      );
      var answered = false;
      unawaited(check.result.then((_) => answered = true));
      await reading.future;
      final watch = Stopwatch()..start();
      await check.cancel();
      expect(watch.elapsed, lessThan(FileCheck.stopGrace));
      File(f).deleteSync();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(answered, isFalse);
    });

    // A multipart ETag is read part by part (patch P's path): it stops too.
    test('cancel in the middle of a multipart check closes the file', () async {
      final f = write(data(bigLength));
      final reading = Completer<void>();
      final check = FileCheck.start(
        f,
        size: bigLength,
        etag: '"$bigParts32MiB"',
        onProgress: (_) {
          if (!reading.isCompleted) reading.complete();
        },
      );
      var answered = false;
      unawaited(check.result.then((_) => answered = true));
      await reading.future;
      final watch = Stopwatch()..start();
      await check.cancel();
      expect(watch.elapsed, lessThan(FileCheck.stopGrace));
      File(f).deleteSync();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(answered, isFalse);
    });
  });

  test('stopped ends a multipart check between two reads', () async {
    final f = write(small);
    var reads = 0;
    final r = await checkFileNow(
      f,
      size: smallLength,
      etag: '"$smallParts1MiB"',
      partSizes: const [mib],
      stopped: () => ++reads > 2,
    );
    expect(r.outcome, FileCheckOutcome.unverifiable);
    expect(r.how, 'canceled');
  });

  // Patch P (docs/DOWNLOADS.md §13.25): the ranges hashed their parts as
  // they wrote them on Android; the check reads only the others.
  group('with part MD5s made while downloading', () {
    String partMd5(Uint8List b, int k) => md5
        .convert(
          Uint8List.sublistView(b, k * mib, ((k + 1) * mib).clamp(0, b.length)),
        )
        .toString();
    KnownParts known(Uint8List b, Iterable<int> parts, {int? fileSize}) =>
        KnownParts(mib, fileSize ?? b.length, {
          for (final k in parts) k: partMd5(b, k),
        });
    Future<FileCheckResult> withParts(
      String f,
      KnownParts parts, {
      String? md5b64,
      void Function(double)? onProgress,
    }) => checkFileNow(
      f,
      size: smallLength,
      etag: '"$smallParts1MiB"',
      md5b64: md5b64,
      known: parts,
      onProgress: onProgress,
    );

    test('every part known: nothing is read', () async {
      final f = write(small);
      final progress = <double>[];
      final r = await withParts(
        f,
        known(small, [0, 1, 2, 3]),
        onProgress: progress.add,
      );
      expect(r.outcome, FileCheckOutcome.verified);
      expect(r.how, 'parts 1 MiB x 4, 4 hashed while downloading');
      expect(r.read, 0);
      expect(progress, isEmpty);
    });

    test('the parts not known are read from the file', () async {
      final f = write(small);
      final r = await withParts(f, known(small, [0, 2]));
      expect(r.outcome, FileCheckOutcome.verified);
      expect(r.how, 'parts 1 MiB x 4, 2 hashed while downloading');
      expect(r.read, smallLength - 2 * mib, reason: 'parts 1 and 3');
    });

    test('damage in a part read from the file fails it', () async {
      final f = write(Uint8List.fromList(small)..[mib + 5] ^= 1);
      final r = await withParts(f, known(small, [0, 2, 3]));
      expect(r.outcome, FileCheckOutcome.damaged);
    });

    test('a known part that is wrong fails it', () async {
      final f = write(small);
      final parts = known(small, [0, 1, 2, 3]);
      parts.md5[1] = '0' * 32;
      final r = await withParts(f, parts);
      expect(r.outcome, FileCheckOutcome.damaged);
    });

    test('with md5chksum too, the multipart ETag is checked', () async {
      final f = write(small);
      final r = await withParts(
        f,
        known(small, [0, 1, 2, 3]),
        md5b64: smallMd5b64,
      );
      expect(r.outcome, FileCheckOutcome.verified);
      expect(r.how, startsWith('parts 1 MiB x 4'));
    });

    test('part MD5s of another size of file are not used', () async {
      final f = write(small);
      final r = await withParts(
        f,
        known(small, [0, 1, 2, 3], fileSize: smallLength + 1),
        md5b64: smallMd5b64,
      );
      expect(r.outcome, FileCheckOutcome.verified);
      expect(r.how, 'md5chksum');
    });

    // Patch Q (docs/DOWNLOADS.md §13.27): a single-part file's whole MD5,
    // made by the engine at the finish, as one part of the file's size.
    Future<FileCheckResult> withWhole(String f, String hex, {int? fileSize}) =>
        checkFileNow(
          f,
          size: smallLength,
          etag: '"$smallMd5"',
          known: KnownParts(smallLength, fileSize ?? smallLength, {0: hex}),
        );

    test('a single-part file\'s MD5 from the engine: nothing is read', () async {
      final f = write(small);
      final r = await withWhole(f, smallMd5);
      expect(r.outcome, FileCheckOutcome.verified);
      expect(r.how, 'md5, hashed by the engine');
      expect(r.read, 0);
    });

    test('a single-part file\'s MD5 from the engine that is wrong fails it',
        () async {
      final f = write(small);
      final r = await withWhole(f, '0' * 32);
      expect(r.outcome, FileCheckOutcome.damaged);
      expect(r.read, 0);
    });

    test('the engine\'s MD5 of another size of file is not used: it is read',
        () async {
      final f = write(small);
      final r = await withWhole(f, '0' * 32, fileSize: smallLength + 1);
      expect(r.outcome, FileCheckOutcome.verified);
      expect(r.how, 'md5');
    });

    test('on its own isolate too', () async {
      final f = write(small);
      final r = await FileCheck.start(
        f,
        size: smallLength,
        etag: '"$smallParts1MiB"',
        known: known(small, [1, 3]),
      ).result;
      expect(r.outcome, FileCheckOutcome.verified);
      expect(r.how, 'parts 1 MiB x 4, 2 hashed while downloading');
    });

    test('the engine\'s file is read as written', () {
      final parts = KnownParts.parse(
        '1048576 3158073\n0 ${'a' * 32}\n2 ${'B' * 32}\nbad\n7 xyz\n',
      )!;
      expect(parts.partSize, mib);
      expect(parts.fileSize, smallLength);
      expect(parts.md5, {0: 'a' * 32, 2: 'b' * 32});
      expect(KnownParts.parse(''), isNull);
      expect(KnownParts.parse('nonsense'), isNull);
    });
  });
}
