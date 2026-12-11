// The frame rate over every page (docs/DESKTOP.md §8.11): off by default,
// a burst of frames summed up on screen and in the activity log, a pause
// in which nothing moved apart from a late frame, and nothing drawn when
// nothing moves.

import 'package:cinemakom/app/l10n/app_localizations.dart';
import 'package:cinemakom/app/widgets/frame_rate_hud.dart';
import 'package:cinemakom/core/diagnostics/event_log.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Something that moves while [moving] is on: it asks for every frame.
class _Mover extends StatefulWidget {
  const _Mover({super.key});

  @override
  State<_Mover> createState() => _MoverState();
}

class _MoverState extends State<_Mover> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );

  set moving(bool on) => on ? _c.repeat() : _c.stop();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

final _mover = GlobalKey<_MoverState>();

Future<void> _pump(WidgetTester tester, {required bool show}) =>
    tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: FrameRateHud(
          show: show,
          child: _Mover(key: _mover),
        ),
      ),
    );

const _frame = Duration(microseconds: 16667);

/// [n] frames while something moves; each reported to the engine's
/// frame times as built in 2 ms and drawn in 5 ms.
Future<void> _frames(
  WidgetTester tester,
  int n, {
  Duration gap = _frame,
}) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(gap);
    final at = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    final us = at.inMicroseconds;
    SchedulerBinding.instance.platformDispatcher.onReportTimings?.call([
      FrameTiming(
        vsyncStart: us,
        buildStart: us,
        buildFinish: us + 2000,
        rasterStart: us + 2000,
        rasterFinish: us + 7000,
        rasterFinishWallTime: us + 7000,
      ),
    ]);
  }
}

Iterable<String> get _perfLines => EventLog.instance.recent
    .where((e) => e.tag == 'perf')
    .map((e) => e.message);

void main() {
  setUp(
    () => FrameRateHud.now = () =>
        SchedulerBinding.instance.currentSystemFrameTimeStamp.inMicroseconds,
  );

  testWidgets('hidden unless asked for', (tester) async {
    await _pump(tester, show: false);
    expect(find.textContaining('fps'), findsNothing);
    await _pump(tester, show: true);
    expect(find.textContaining('fps'), findsOneWidget);
  });

  testWidgets('a burst: its fps, frame gaps, work and wheel, on screen '
      'and in the log', (tester) async {
    await _pump(tester, show: true);
    await tester.sendEventToBinding(
      const PointerScrollEvent(
        position: Offset(100, 100),
        scrollDelta: Offset(0, 80),
      ),
    );
    _mover.currentState!.moving = true;
    await _frames(tester, 20);
    await tester.sendEventToBinding(
      const PointerScrollEvent(
        timeStamp: Duration(milliseconds: 40),
        position: Offset(100, 100),
        scrollDelta: Offset(0, 80),
      ),
    );
    // One frame shown twice (33.3 ms), then on at 60 fps.
    await _frames(tester, 1, gap: _frame * 2);
    await _frames(tester, 9);
    _mover.currentState!.moving = false;
    await tester.pump(const Duration(seconds: 2));
    expect(_perfLines, hasLength(1));
    expect(_perfLines.single, contains('17×'));
    expect(_perfLines.single, contains('33×1, 1 late'));
    expect(_perfLines.single, contains('wheel 2 events of 80.0 px'));
    expect(find.textContaining('fps · screen'), findsOneWidget);
    expect(
      find.textContaining('16.7 ms apart, longest 33.3 · 1 late'),
      findsOneWidget,
    );
    expect(find.text('Longest build 2.0 ms, raster 5.0 ms'), findsOneWidget);
    expect(
      find.text('Wheel: 2 events of 80.0 px, 40.0 ms apart'),
      findsOneWidget,
    );
  });

  testWidgets('a pause between two strokes is no slow frame', (tester) async {
    await _pump(tester, show: true);
    _mover.currentState!.moving = true;
    await _frames(tester, 12);
    // Nothing moves for 150 ms, then it moves again.
    _mover.currentState!.moving = false;
    await tester.pump(_frame);
    await tester.pump(const Duration(milliseconds: 150));
    _mover.currentState!.moving = true;
    await _frames(tester, 12);
    _mover.currentState!.moving = false;
    await tester.pump(const Duration(seconds: 2));
    final line = _perfLines.single;
    expect(line, contains('60.0 fps'));
    // The 150 ms is a pause (so is the wait before the first move), not a
    // late frame.
    expect(line, contains('gaps ms 17×23, 0 late, 2 pauses'));
  });

  // Windows draws at the screen's rate: 10 s of scrolling at 300 Hz is a
  // burst of 3,000 frames. The panel sums it up every 250 ms while it
  // lasts; it once sorted every gap once per gap (O(n² log n)), and each
  // update took ~240 ms on the owner's PC: the scrolling it was measuring
  // stuttered (docs/DESKTOP.md §8.13).
  testWidgets('a long burst at 300 Hz stays cheap to sum up', (tester) async {
    await _pump(tester, show: true);
    _mover.currentState!.moving = true;
    var slowest = Duration.zero;
    final watch = Stopwatch();
    for (var i = 0; i < 3000; i++) {
      watch
        ..reset()
        ..start();
      await _frames(tester, 1, gap: const Duration(microseconds: 3333));
      watch.stop();
      if (watch.elapsed > slowest) slowest = watch.elapsed;
    }
    _mover.currentState!.moving = false;
    await tester.pump(const Duration(seconds: 2));
    expect(_perfLines.single, contains('300.0 fps'));
    // Here: ~7 ms a frame now, ~135 ms before (the owner's PC: ~240).
    expect(slowest, lessThan(const Duration(milliseconds: 50)));
  });

  testWidgets('a lone frame (its own update) is no burst: nothing changes', (
    tester,
  ) async {
    await _pump(tester, show: true);
    _mover.currentState!.moving = true;
    await _frames(tester, 5);
    _mover.currentState!.moving = false;
    await tester.pump(const Duration(seconds: 2));
    // The summary's own frame.
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(_perfLines, hasLength(1));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
