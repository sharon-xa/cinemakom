import 'dart:io';

import 'package:cinemakom/core/platform/keep_awake.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

class _Blocker implements SleepBlocker {
  _Blocker({this.works = true});
  final bool works;
  final calls = <String>[];

  @override
  bool block() {
    calls.add('block');
    return works;
  }

  @override
  void release() => calls.add('release');
}

void main() {
  test('awake while downloading, and a minute after the last one', () {
    fakeAsync((async) {
      final blocker = _Blocker();
      final awake = DownloadsKeepAwake(blocker)..downloading(false);
      expect(blocker.calls, isEmpty);
      awake
        ..downloading(true)
        ..downloading(true);
      expect(blocker.calls, ['block']);
      awake.downloading(false);
      async.elapse(const Duration(seconds: 59));
      expect(blocker.calls, ['block']);
      async.elapse(const Duration(seconds: 1));
      expect(blocker.calls, ['block', 'release']);
      awake.downloading(true);
      expect(blocker.calls, ['block', 'release', 'block']);
    });
  });

  test('the gap between two downloads never lets go', () {
    fakeAsync((async) {
      final blocker = _Blocker();
      final awake = DownloadsKeepAwake(blocker)
        ..downloading(true)
        ..downloading(false);
      async.elapse(const Duration(seconds: 30));
      awake.downloading(true);
      async.elapse(const Duration(hours: 3));
      expect(blocker.calls, ['block']);
    });
  });

  test('a dispose lets go at once and leaves no timer', () {
    fakeAsync((async) {
      final blocker = _Blocker();
      DownloadsKeepAwake(blocker)
        ..downloading(true)
        ..downloading(false)
        ..dispose();
      expect(blocker.calls, ['block', 'release']);
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('refused by the system: asked again, never released', () {
    final blocker = _Blocker(works: false);
    DownloadsKeepAwake(blocker)
      ..downloading(true)
      ..downloading(false)
      ..downloading(true)
      ..dispose();
    expect(blocker.calls, ['block', 'block']);
  });

  test('Windows takes the request, again after a release', () {
    final blocker = WindowsSleepBlocker();
    expect(blocker.block(), isTrue);
    expect(blocker.block(), isTrue);
    blocker
      ..release()
      ..release();
    expect(blocker.block(), isTrue);
    blocker.release();
  }, skip: !Platform.isWindows);
}
