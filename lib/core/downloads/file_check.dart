// Checks a finished download against the CDN's checksum (docs/DOWNLOADS.md
// §13 rule 12, docs/API.md §3 "The ETag is a checksum"), in one read of the
// file, on a background isolate.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// What a check found.
enum FileCheckOutcome {
  /// The size is right and the checksum that applies matches.
  verified,

  /// The size or the checksum is wrong: the file isn't the server's.
  damaged,

  /// Nothing to check it against (no ETag, or one of an unknown form, and no
  /// `x-amz-meta-md5chksum`): kept, never called damaged.
  unverifiable,
}

class FileCheckResult {
  const FileCheckResult(
    this.outcome,
    this.how, {
    this.took = Duration.zero,
    this.read,
  });

  final FileCheckOutcome outcome;

  /// What was compared, for the log: `size`, `md5`, `md5chksum`,
  /// `parts 32 MiB x 3`, or why nothing could be.
  final String how;
  final Duration took;

  /// The bytes read from the file, when not all of it (part MD5s made while
  /// downloading, patch P): the log's speed is of what was read.
  final int? read;

  @override
  String toString() => '${outcome.name} ($how, ${took.inMilliseconds} ms)';
}

/// The two part sizes the CDN's multipart uploads use (API.md §3): every
/// multipart ETag seen fits exactly one of them.
const cdnPartSizes = [32 << 20, 1 << 30];

/// Part MD5s made while the file downloaded (Android in ranges, patch P,
/// docs/DOWNLOADS.md §13.25): each range hashed the parts it holds as it
/// wrote them, so the check reads only the parts that aren't here.
class KnownParts {
  const KnownParts(this.partSize, this.fileSize, this.md5);

  final int partSize;
  final int fileSize;

  /// Lowercase hex MD5s by part index.
  final Map<int, String> md5;

  /// From the engine's file: `<part size> <file size>`, then
  /// `<index> <hex>` a line. Null when it isn't that.
  static KnownParts? parse(String text) {
    final lines = const LineSplitter().convert(text.trim());
    if (lines.isEmpty) return null;
    final head = lines.first.trim().split(' ');
    final partSize = head.isNotEmpty ? int.tryParse(head[0]) : null;
    final fileSize = head.length > 1 ? int.tryParse(head[1]) : null;
    if (partSize == null || partSize <= 0 || fileSize == null) return null;
    final md5 = <int, String>{};
    for (final line in lines.skip(1)) {
      final bits = line.trim().split(' ');
      if (bits.length != 2) continue;
      final k = int.tryParse(bits[0]);
      final hex = bits[1].toLowerCase();
      if (k == null || k < 0 || !_plain.hasMatch(hex)) continue;
      md5[k] = hex;
    }
    return KnownParts(partSize, fileSize, md5);
  }
}

final _plain = RegExp(r'^[0-9a-f]{32}$');
final _multipart = RegExp(r'^([0-9a-f]{32})-(\d+)$');

/// How [file] of [length] bytes would be checked: the whole file's MD5
/// against a hex value, or part MD5s at a part size against the multipart
/// ETag. `null` when no rule applies.
sealed class _Plan {
  const _Plan(this.how);
  final String how;
}

class _Whole extends _Plan {
  const _Whole(this.hex, super.how);
  final String hex;
}

class _Parts extends _Plan {
  const _Parts(this.partSize, this.etag, super.how);
  final int partSize;
  final String etag;
}

String _unquote(String etag) {
  var e = etag.trim();
  if (e.startsWith('W/')) e = e.substring(2);
  if (e.length >= 2 && e.startsWith('"') && e.endsWith('"')) {
    e = e.substring(1, e.length - 1);
  }
  return e.toLowerCase();
}

String? _hexOfBase64(String b64) {
  try {
    final bytes = base64.decode(b64.trim());
    if (bytes.length != 16) return null;
    return [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();
  } on FormatException {
    return null;
  }
}

/// One MD5 a file needs at most: the whole file's when it can be compared
/// with something, else the parts' (rule 12's order: plain ETag,
/// `md5chksum`, multipart ETag).
_Plan? _plan(int length, String? etag, String? md5b64, List<int> partSizes) {
  final tag = etag == null ? null : _unquote(etag);
  if (tag != null && _plain.hasMatch(tag)) return _Whole(tag, 'md5');
  if (md5b64 != null) {
    final hex = _hexOfBase64(md5b64);
    if (hex != null) return _Whole(hex, 'md5chksum');
  }
  final m = tag == null ? null : _multipart.firstMatch(tag);
  if (m == null) return null;
  final parts = int.parse(m.group(2)!);
  if (parts < 1) return null;
  // The part size the count fits; with one part, any size over the file
  // gives the same answer.
  for (final size in [...partSizes]..sort((a, b) => b.compareTo(a))) {
    final count = length == 0 ? 1 : (length + size - 1) ~/ size;
    if (count == parts) {
      final mib = size >> 20;
      return _Parts(
        size,
        tag!,
        'parts ${mib >= 1024 ? "${mib >> 10} GiB" : "$mib MiB"} x $parts',
      );
    }
  }
  return null;
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// Checks [path] here, on this isolate: use [FileCheck.start] from the app.
/// [onProgress] gets the fraction read, now and then. When [stopped] says
/// so, between two reads, it stops: the file is closed and the answer is
/// [FileCheckOutcome.unverifiable], `canceled`.
Future<FileCheckResult> checkFileNow(
  String path, {
  required int? size,
  required String? etag,
  String? md5b64,
  List<int> partSizes = cdnPartSizes,
  KnownParts? known,
  void Function(double fraction)? onProgress,
  bool Function()? stopped,
}) async {
  final watch = Stopwatch()..start();
  FileCheckResult done(FileCheckOutcome o, String how, {int? read}) =>
      FileCheckResult(o, how, took: watch.elapsed, read: read);

  final file = File(path);
  final int length;
  try {
    length = await file.length();
  } on FileSystemException {
    return done(FileCheckOutcome.damaged, 'no file');
  }
  final sizeWrong = size != null && length != size;
  var plan = _plan(length, etag, md5b64, partSizes);
  // With part MD5s made while downloading, the multipart ETag is checked
  // rather than md5chksum (both hold, API.md §3): its known parts aren't
  // read again
  if (known != null && known.fileSize == length && known.md5.isNotEmpty) {
    final parts = _plan(length, etag, null, [known.partSize]);
    if (parts is _Parts) plan = parts;
  } else {
    known = null;
  }
  // With nothing else to check against, the size decides. With a checksum,
  // the checksum does: a match is the server's file byte for byte, so a
  // size field that disagrees is the field's mistake, and a good file is
  // never deleted for it.
  if (plan == null) {
    if (sizeWrong) {
      return done(FileCheckOutcome.damaged, 'size $length, not $size');
    }
    return done(
      FileCheckOutcome.unverifiable,
      etag == null ? 'no ETag' : 'ETag of unknown form',
    );
  }
  String noted(String how) =>
      sizeWrong ? '$how; the size field said $size, not $length' : how;

  // A single-part file's MD5, made by the engine when the file was whole
  // (patch Q, docs/DOWNLOADS.md §13.27), as one part of the file's size:
  // the whole file's, so nothing is read here
  if (plan is _Whole &&
      known != null &&
      known.partSize >= length &&
      known.md5[0] != null) {
    return done(
      known.md5[0] == plan.hex
          ? FileCheckOutcome.verified
          : FileCheckOutcome.damaged,
      noted('${plan.how}, hashed by the engine'),
      read: 0,
    );
  }

  if (plan is _Parts) {
    return _checkParts(
      file,
      length,
      plan,
      known?.partSize == plan.partSize ? known!.md5 : const {},
      onProgress,
      stopped,
      (o, how, {read}) => done(o, noted(how), read: read),
    );
  }

  final digest = _DigestSink();
  final sink = md5.startChunkedConversion(digest);
  final raf = await file.open();
  try {
    final buffer = Uint8List(4 << 20);
    var read = 0;
    var reported = 0;
    while (true) {
      if (stopped?.call() ?? false) {
        return done(FileCheckOutcome.unverifiable, 'canceled');
      }
      final n = await raf.readInto(buffer);
      if (n == 0) break;
      sink.add(Uint8List.sublistView(buffer, 0, n));
      read += n;
      if (onProgress != null && length > 0 && read - reported >= 64 << 20) {
        reported = read;
        onProgress(read / length);
      }
    }
    if (read != length) {
      return done(FileCheckOutcome.damaged, 'read $read of $length');
    }
  } on FileSystemException catch (e) {
    return done(FileCheckOutcome.damaged, 'unreadable: ${e.osError?.message}');
  } finally {
    await raf.close();
  }

  final whole = plan as _Whole;
  sink.close();
  final sum = digest.value.toString();
  return done(
    sum == whole.hex ? FileCheckOutcome.verified : FileCheckOutcome.damaged,
    noted(whole.how),
  );
}

/// The multipart ETag of [plan] against [file] of [length] bytes: each
/// part's MD5 from [known] (made while downloading), else read from the
/// file. [onProgress] gets the fraction of the bytes to read; [stopped]
/// ends it between two reads, as in [checkFileNow].
Future<FileCheckResult> _checkParts(
  File file,
  int length,
  _Parts plan,
  Map<int, String> known,
  void Function(double fraction)? onProgress,
  bool Function()? stopped,
  FileCheckResult Function(FileCheckOutcome, String, {int? read}) done,
) async {
  final partSize = plan.partSize;
  final count = length == 0 ? 1 : (length + partSize - 1) ~/ partSize;
  int sizeOf(int k) => k == count - 1 ? length - k * partSize : partSize;
  var toRead = 0;
  var hashed = 0;
  for (var k = 0; k < count; k++) {
    if (known.containsKey(k)) {
      hashed++;
    } else {
      toRead += sizeOf(k);
    }
  }
  final how = hashed == 0
      ? plan.how
      : '${plan.how}, $hashed hashed while downloading';
  final digests = BytesBuilder(copy: false);
  final raf = toRead > 0 ? await file.open() : null;
  try {
    final buffer = Uint8List(4 << 20);
    var read = 0;
    var reported = 0;
    for (var k = 0; k < count; k++) {
      final hex = known[k];
      if (hex != null) {
        digests.add([
          for (var i = 0; i < 32; i += 2)
            int.parse(hex.substring(i, i + 2), radix: 16),
        ]);
        continue;
      }
      final digest = _DigestSink();
      final sink = md5.startChunkedConversion(digest);
      await raf!.setPosition(k * partSize);
      var left = sizeOf(k);
      while (left > 0) {
        if (stopped?.call() ?? false) {
          return done(FileCheckOutcome.unverifiable, 'canceled');
        }
        final n = await raf.readInto(
          buffer,
          0,
          left < buffer.length ? left : buffer.length,
        );
        if (n == 0) {
          return done(
            FileCheckOutcome.damaged,
            'read ${read + sizeOf(k) - left} of $toRead',
          );
        }
        sink.add(Uint8List.sublistView(buffer, 0, n));
        left -= n;
        read += n;
        if (onProgress != null && read - reported >= 64 << 20) {
          reported = read;
          onProgress(read / toRead);
        }
      }
      sink.close();
      digests.add(digest.value!.bytes);
    }
  } on FileSystemException catch (e) {
    return done(FileCheckOutcome.damaged, 'unreadable: ${e.osError?.message}');
  } finally {
    await raf?.close();
  }
  final all = digests.takeBytes();
  final sum = '${md5.convert(all)}-${all.length ~/ 16}';
  return done(
    sum == plan.etag ? FileCheckOutcome.verified : FileCheckOutcome.damaged,
    how,
    read: hashed == 0 ? null : toRead,
  );
}

/// A check running on its own isolate.
class FileCheck {
  /// A check that gives [result] (tests); [start] runs a real one.
  FileCheck(this.result, [FutureOr<void> Function()? cancel])
    : _cancel = cancel ?? (() {});

  /// The outcome; never throws (a problem running the check is reported
  /// as [FileCheckOutcome.unverifiable], never as damaged).
  final Future<FileCheckResult> result;
  final FutureOr<void> Function() _cancel;

  /// Stops reading; [result] then never completes. Completes once the
  /// file is closed: on Windows a file that is still open can't be deleted
  /// or moved, so wait for it before touching the file.
  Future<void> cancel() async => _cancel();

  /// How long [cancel] waits for the check to close the file before it
  /// kills the isolate (which leaves the file open until the app exits).
  static const stopGrace = Duration(seconds: 2);

  /// Starts checking [path] on a new isolate.
  static FileCheck start(
    String path, {
    required int? size,
    required String? etag,
    String? md5b64,
    KnownParts? known,
    void Function(double fraction)? onProgress,
  }) {
    final out = Completer<FileCheckResult>();
    final exited = Completer<void>();
    final port = ReceivePort();
    Isolate? isolate;
    SendPort? control;
    var canceled = false;
    port.listen((message) {
      if (message is SendPort) {
        control = message;
        if (canceled) message.send(true);
      } else if (message == null) {
        // The isolate ended (onExit): its file is closed.
        port.close();
        if (!exited.isCompleted) exited.complete();
        if (!out.isCompleted && !canceled) {
          // It ended without an answer (an error inside).
          out.complete(
            const FileCheckResult(
              FileCheckOutcome.unverifiable,
              'check failed',
            ),
          );
        }
      } else if (canceled) {
        // Nothing more is reported after a cancel.
      } else if (message is double) {
        onProgress?.call(message);
      } else if (message is List &&
          message.length == 4 &&
          message[0] is int &&
          !out.isCompleted) {
        out.complete(
          FileCheckResult(
            FileCheckOutcome.values[message[0] as int],
            message[1] as String,
            took: Duration(microseconds: message[2] as int),
            read: message[3] as int?,
          ),
        );
      }
    });
    unawaited(
      Isolate.spawn(
        _run,
        (
          port.sendPort,
          path,
          size,
          etag,
          md5b64,
          known == null ? null : (known.partSize, known.fileSize, known.md5),
        ),
        onExit: port.sendPort,
        onError: port.sendPort,
        errorsAreFatal: true,
      ).then<void>((i) => isolate = i).catchError((Object _) {
        port.close();
        if (!exited.isCompleted) exited.complete();
        if (!out.isCompleted && !canceled) {
          out.complete(
            const FileCheckResult(
              FileCheckOutcome.unverifiable,
              'check failed to start',
            ),
          );
        }
      }),
    );
    return FileCheck(out.future, () async {
      if (!canceled) {
        canceled = true;
        // Asked, not killed: killed, the isolate would leave the file open
        // (`finally` never runs), and Windows can't delete an open file.
        control?.send(true);
      }
      await exited.future.timeout(
        FileCheck.stopGrace,
        onTimeout: () {
          isolate?.kill(priority: Isolate.immediate);
          port.close();
          if (!exited.isCompleted) exited.complete();
        },
      );
    });
  }
}

Future<void> _run(
  (SendPort, String, int?, String?, String?, (int, int, Map<int, String>)?)
  args,
) async {
  final (port, path, size, etag, md5b64, parts) = args;
  final control = ReceivePort();
  var stop = false;
  control.listen((_) => stop = true);
  port.send(control.sendPort);
  try {
    final r = await checkFileNow(
      path,
      size: size,
      etag: etag,
      md5b64: md5b64,
      known: parts == null ? null : KnownParts(parts.$1, parts.$2, parts.$3),
      onProgress: port.send,
      stopped: () => stop,
    );
    if (!stop) {
      port.send([r.outcome.index, r.how, r.took.inMicroseconds, r.read]);
    }
  } finally {
    control.close();
  }
}

/// Starts a check of a finished download: [FileCheck.start], or a fake.
typedef StartFileCheck = FileCheck Function(
  String path, {
  required int? size,
  required String? etag,
  String? md5b64,
  KnownParts? known,
  void Function(double fraction)? onProgress,
});
