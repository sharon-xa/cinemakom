import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:material_ui/material_ui.dart';

import '../../core/diagnostics/event_log.dart';
import '../l10n/app_localizations.dart';
import '../shell/nav_layout.dart';
import '../theme/marquee_colors.dart';
import '../theme/marquee_text.dart';

/// The frame rate over every page, while Settings → Help → "Frame rate on
/// screen" is on (docs/DESKTOP.md §8.11): to check how smooth the app is
/// on a given machine.
///
/// It notes each frame the app draws (its time on the frame clock, and
/// whether it already asked for the next one: an animation under way
/// does) and reads the engine's frame times (`FrameTiming`) for how long
/// they took, so it costs next to nothing and shows what the app drew,
/// not what the screen showed. A run of frames with less than [_pause]
/// between them is one *burst* (a scroll, a glide, an animation); the
/// panel shows the current or the last one: its frames per second while
/// something moved, how far apart those frames were (a *late* frame came
/// more than half a frame after it was wanted), the longest build and
/// raster, and what the mouse wheel sent during it. A pause in which
/// nothing moved, say between two strokes of the wheel, is no slow frame:
/// the log counts those pauses apart. Each burst is also one line in the
/// activity log (`perf`). When nothing moves, nothing is drawn: a panel
/// update is a frame of its own, alone, and a burst needs [_least] frames.
class FrameRateHud extends StatefulWidget {
  const FrameRateHud({super.key, required this.show, required this.child});

  final bool show;
  final Widget child;

  /// Now, in microseconds on the system's monotonic clock (the frame
  /// clock's), so a wheel event can be put in its burst.
  @visibleForTesting
  static int Function() now = () => Timeline.now;

  @override
  State<FrameRateHud> createState() => _FrameRateHudState();
}

/// Frames further apart than this belong to different bursts.
const _pause = Duration(milliseconds: 250);

/// A burst is summed up when no frame has come for this long: more than
/// the engine's batching of frame times (every second in release builds).
const _quiet = Duration(milliseconds: 1500);

/// The fewest frames that count as a burst.
const _least = 3;

/// How often the panel follows a burst under way.
const _refresh = Duration(milliseconds: 250);

/// A frame the app drew: when (µs on the frame clock) and whether it had
/// already asked for the next.
typedef _Frame = ({int at, bool wanted});

/// How long a frame took, from the engine (µs).
typedef _Work = ({int vsync, int build, int raster});

class _Wheel {
  _Wheel(this.at, this.arrived, this.delta);

  /// The device's time.
  final Duration at;

  /// When it came, on [FrameRateHud.now]'s clock.
  final int arrived;
  final double delta;
}

/// One burst, ready to show.
class _Summary {
  _Summary(
    List<_Frame> frames,
    Iterable<_Work> work,
    List<_Wheel> wheel,
    this.refreshRate,
  ) : count = frames.length,
      seconds = (frames.last.at - frames.first.at) / 1e6,
      gaps = [
        for (var i = 1; i < frames.length; i++)
          if (frames[i - 1].wanted) (frames[i].at - frames[i - 1].at) / 1000,
      ],
      pauses = [
        for (var i = 1; i < frames.length; i++)
          if (!frames[i - 1].wanted) (frames[i].at - frames[i - 1].at) / 1000,
      ],
      build = work.fold(0, (m, w) => w.build > m ? w.build : m) / 1000,
      raster = work.fold(0, (m, w) => w.raster > m ? w.raster : m) / 1000,
      wheelEvents = wheel.length,
      wheelDelta = wheel.isEmpty
          ? 0
          : wheel.map((w) => w.delta.abs()).reduce((a, b) => a + b) /
                wheel.length,
      wheelGaps = [
        for (var i = 1; i < wheel.length; i++)
          (wheel[i].at - wheel[i - 1].at).inMicroseconds / 1000,
      ]..sort();

  final int count;
  final double seconds;

  /// The time to each frame from one that wanted it (ms).
  final List<double> gaps;

  /// The time to each frame from one that didn't: nothing moved (ms).
  final List<double> pauses;
  final double build;
  final double raster;
  final double refreshRate;
  final int wheelEvents;
  final double wheelDelta;
  final List<double> wheelGaps;

  /// Frames a second while something moved.
  double get fps {
    if (gaps.isEmpty) return 0;
    final ms = gaps.reduce((a, b) => a + b);
    return ms > 0 ? gaps.length * 1000 / ms : 0;
  }

  /// Sorted once: the panel reads these on every rebuild, and a long burst
  /// at a high refresh rate has thousands of gaps (300 Hz: 3,000 in 10 s).
  late final List<double> _sorted = [...gaps]..sort();

  late final double typicalGap = gaps.isEmpty
      ? 0
      : _sorted[_sorted.length ~/ 2];

  late final double longestGap = gaps.isEmpty ? 0 : _sorted.last;

  /// Frames that came more than half a frame late.
  late final int late = () {
    final limit = typicalGap * 1.5;
    return gaps.where((g) => g > limit).length;
  }();

  double get typicalWheelGap =>
      wheelGaps.isEmpty ? 0 : wheelGaps[wheelGaps.length ~/ 2];

  double get shortestWheelGap => wheelGaps.isEmpty ? 0 : wheelGaps.first;

  /// How often each frame gap (rounded to the millisecond) came, most
  /// common first: `17×45 33×2`.
  String get gapCounts {
    final counts = <int, int>{};
    for (final g in gaps) {
      counts.update(g.round(), (n) => n + 1, ifAbsent: () => 1);
    }
    final sorted = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return sorted.take(6).map((e) => '${e.key}×${e.value}').join(' ');
  }

  String get logLine {
    String ms(double v) => v.toStringAsFixed(1);
    final wheel = wheelEvents == 0
        ? 'no wheel'
        : 'wheel $wheelEvents events of ${ms(wheelDelta)} px, '
              '${ms(typicalWheelGap)} ms apart (shortest '
              '${ms(shortestWheelGap)})';
    final longestPause = pauses.fold(0.0, (a, b) => a > b ? a : b);
    return '$count frames in ${seconds.toStringAsFixed(2)} s: '
        '${fps.toStringAsFixed(1)} fps (screen ${refreshRate.round()} Hz); '
        'gaps ms $gapCounts, $late late, ${pauses.length} pauses '
        '(nothing moving, up to ${ms(longestPause)} ms); build up to '
        '${ms(build)} ms, raster up to ${ms(raster)} ms; $wheel';
  }
}

/// Notes each frame's time and whether it wanted the next, for the
/// panels that listen. A persistent frame callback can't be removed, so
/// one is added once and does nothing while nobody listens.
abstract final class _Frames {
  static final listeners = <void Function(_Frame)>{};
  static bool _hooked = false;

  static void hook() {
    if (_hooked) return;
    _hooked = true;
    final scheduler = SchedulerBinding.instance;
    scheduler.addPersistentFrameCallback((_) {
      if (listeners.isEmpty) return;
      final at = scheduler.currentSystemFrameTimeStamp.inMicroseconds;
      // After the whole frame: an animation has asked for its next by then.
      scheduler.addPostFrameCallback((_) {
        final frame = (at: at, wanted: scheduler.hasScheduledFrame);
        for (final l in [...listeners]) {
          l(frame);
        }
      });
    });
  }
}

class _FrameRateHudState extends State<FrameRateHud> {
  final _frames = <_Frame>[];
  final _work = <_Work>[];
  final _wheel = <_Wheel>[];
  _Summary? _shown;
  Timer? _end;
  int _updated = 0;
  bool _listening = false;

  @override
  void initState() {
    super.initState();
    _listen(widget.show);
  }

  @override
  void didUpdateWidget(FrameRateHud old) {
    super.didUpdateWidget(old);
    if (old.show != widget.show) _listen(widget.show);
  }

  void _listen(bool on) {
    if (on == _listening) return;
    _listening = on;
    if (on) {
      _Frames.hook();
      _Frames.listeners.add(_onFrame);
      SchedulerBinding.instance.addTimingsCallback(_onTimings);
    } else {
      _Frames.listeners.remove(_onFrame);
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
      _end?.cancel();
      _frames.clear();
      _work.clear();
      _wheel.clear();
      _shown = null;
    }
  }

  @override
  void dispose() {
    _listen(false);
    super.dispose();
  }

  double get _refreshRate => View.of(context).display.refreshRate;

  void _onFrame(_Frame frame) {
    if (!mounted) return;
    if (_frames.isNotEmpty &&
        frame.at - _frames.last.at > _pause.inMicroseconds) {
      _finish();
    }
    _frames.add(frame);
    _end?.cancel();
    _end = Timer(_quiet, _finish);
    if (_frames.length >= _least &&
        frame.at - _updated >= _refresh.inMicroseconds) {
      _updated = frame.at;
      // Outside the frame: while things move, the next frame shows it.
      final summary = _summary(_frames);
      Timer.run(() {
        if (mounted && _listening) setState(() => _shown = summary);
      });
    }
  }

  void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      _work.add((
        vsync: t.timestampInMicroseconds(FramePhase.vsyncStart),
        build: t.buildDuration.inMicroseconds,
        raster: t.rasterDuration.inMicroseconds,
      ));
    }
  }

  /// [frames] with the work and the wheel events of their time: the work
  /// a frame either side (the engine dates a frame by its vsync, the app
  /// by the frame's target, a frame apart), the wheel from a pause before
  /// (the notch that started it).
  _Summary _summary(List<_Frame> frames) {
    const frame = 20000;
    final from = frames.first.at, to = frames.last.at;
    return _Summary(
      frames,
      _work.where((w) => w.vsync >= from - frame && w.vsync <= to + frame),
      _wheel
          .where(
            (w) => w.arrived >= from - _pause.inMicroseconds && w.arrived <= to,
          )
          .toList(),
      _refreshRate,
    );
  }

  /// The burst is over: shown and logged, if it was one.
  void _finish() {
    _end?.cancel();
    if (_frames.length >= _least && mounted) {
      final summary = _summary(_frames);
      logEvent('perf', summary.logLine);
      setState(() => _shown = summary);
    }
    _frames.clear();
    // Kept a while: the frame times of a burst still under way may come.
    final old = FrameRateHud.now() - const Duration(seconds: 10).inMicroseconds;
    _wheel.removeWhere((w) => w.arrived < old);
    _work.removeWhere((w) => w.vsync < old);
  }

  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final d = event.scrollDelta;
    _wheel.add(
      _Wheel(event.timeStamp, FrameRateHud.now(), d.dy != 0 ? d.dy : d.dx),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    final narrow = MediaQuery.sizeOf(context).width < Breakpoints.wide;
    final padding = MediaQuery.paddingOf(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        Listener(
          // Also over empty space, where nothing else takes the event.
          behavior: HitTestBehavior.translucent,
          onPointerSignal: widget.show ? _onSignal : null,
          child: widget.child,
        ),
        if (widget.show)
          PositionedDirectional(
            end: MarqueeSpace.m,
            // Phones: under the status bar, clear of the floating tab bar.
            top: narrow ? padding.top + MarqueeSpace.s : null,
            bottom: narrow ? null : MarqueeSpace.m + padding.bottom,
            child: IgnorePointer(child: _Panel(shown)),
          ),
      ],
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel(this.summary);

  final _Summary? summary;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = MarqueeText.of(context);
    const figures = [FontFeature.tabularFigures()];
    final small = text.caption.copyWith(
      color: MarqueeColors.creamSoft,
      fontFeatures: figures,
    );
    final s = summary;
    String ms(double v) => v.toStringAsFixed(1);
    final hz = View.of(context).display.refreshRate.round();
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: MarqueeColors.booth,
        borderRadius: BorderRadius.all(MarqueeRadius.thumb),
        border: Border.fromBorderSide(
          BorderSide(color: MarqueeColors.velvetStrong),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: MarqueeSpace.m,
          vertical: MarqueeSpace.s,
        ),
        child: DefaultTextStyle(
          style: small,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                s == null
                    ? l10n.frameRateWaiting(hz)
                    : l10n.frameRateFps(s.fps.toStringAsFixed(0), hz),
                style: text.label.copyWith(
                  color: MarqueeColors.bulb,
                  fontFeatures: figures,
                ),
              ),
              if (s != null) ...[
                Text(
                  l10n.frameRateGaps(
                    ms(s.typicalGap),
                    ms(s.longestGap),
                    s.late,
                  ),
                ),
                Text(l10n.frameRateWork(ms(s.build), ms(s.raster))),
                Text(
                  s.wheelEvents == 0
                      ? l10n.frameRateNoWheel
                      : l10n.frameRateWheel(
                          s.wheelEvents,
                          ms(s.wheelDelta),
                          ms(s.typicalWheelGap),
                        ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
