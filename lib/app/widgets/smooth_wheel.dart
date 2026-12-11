import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show clampDouble;
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, Ticker;
import 'package:material_ui/material_ui.dart';

/// A mouse wheel that glides (docs/DESKTOP.md §8.11, owner 2026-12-08).
///
/// Flutter moves a list by the whole notch at once (`pointerScroll`), so a
/// wheel scrolls in jumps while a finger or a touchpad glides. This keeps
/// Flutter's choice of what scrolls and how far (nested lists, Shift for
/// sideways, the ends, a page's snapping) and changes only the motion: the
/// list goes back to where it was and glides to where the notch put it.
///
/// The glide is Firefox's curve for the wheel (`ScrollAnimationBezierPhysics`):
/// each notch starts a curve from where the list is shown, **at the speed
/// it's already moving**, to the new end, and the curve eases out into it.
/// A curve lasts twice the time between the last notches, from [shortest]
/// to [longest]. Firefox's own 50 ms shortest stops the list between the
/// strokes of a finger on the wheel (a third of the frames stood still);
/// from 150 ms the strokes flow into one motion (§8.11).
/// Positions come from the frame's time, so every frame moves (none is lost
/// when a notch comes) at any frame rate. Notches add up: it glides on to
/// their sum, never losing distance.
///
/// Only a mouse's wheel: a touchpad scrolls by its own gestures (drags) and
/// keeps them. Anything else that listens to the wheel (the player's
/// volume) gets the event as before.
class SmoothWheel extends StatefulWidget {
  const SmoothWheel({super.key, required this.child});

  final Widget child;

  /// The shortest and longest a glide takes (measured against strokes,
  /// steady and uneven notches, docs/DESKTOP.md §8.11; Firefox has 50 and
  /// 150, Chrome 100 to 200).
  static const shortest = Duration(milliseconds: 150);
  static const longest = Duration(milliseconds: 200);

  /// A glide lasts this many times the recent time between notches
  /// (Firefox's `durationToIntervalRatio`, 200 %).
  static const intervalRatio = 2.0;

  /// Off with `CINEMAKOM_SMOOTH_WHEEL=0` in the environment: the wheel then
  /// jumps a notch at a time, as Flutter does, for comparing the two in one
  /// build (docs/DESKTOP.md §8.13).
  static final enabled = Platform.environment['CINEMAKOM_SMOOTH_WHEEL'] != '0';

  @override
  State<SmoothWheel> createState() => _SmoothWheelState();
}

/// Where a list was before the wheel moved it, and how far the wheel moved
/// it, while one batch of pointer events is handled.
class _Move {
  _Move(this.from, this.delta);

  final double from;
  double delta;
}

class _SmoothWheelState extends State<SmoothWheel> {
  /// A mouse wheel event is being handled: the scrolls it causes are
  /// turned into glides once it's done.
  bool _wheel = false;

  /// When the batch's notch came (the device's time).
  Duration _at = Duration.zero;

  /// The glides under way when the event came: a notch continues them.
  Map<ScrollPosition, _Motion> _carry = const {};

  final _moves = <ScrollPositionWithSingleContext, _Move>{};

  /// This listener is above every page, so it sees the event before
  /// Flutter hands it to the list that takes it (the binding does that
  /// last, after every listener).
  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.kind != PointerDeviceKind.mouse) {
      return;
    }
    _at = event.timeStamp;
    if (_wheel) return;
    _wheel = true;
    _carry = {for (final g in _Glide.live.values) g.position: g.motion};
    // After the whole batch of events, before the next frame.
    scheduleMicrotask(_glide);
  }

  bool _onScroll(ScrollUpdateNotification n) {
    if (!_wheel || n.dragDetails != null) return false;
    final delta = n.scrollDelta ?? 0;
    final context = n.context;
    if (delta == 0 || context == null) return false;
    final position = Scrollable.maybeOf(context)?.position;
    if (position is! ScrollPositionWithSingleContext) return false;
    final move = _moves[position];
    if (move == null) {
      _moves[position] = _Move(n.metrics.pixels - delta, delta);
    } else {
      move.delta += delta;
    }
    return false;
  }

  void _glide() {
    _wheel = false;
    final moves = Map.of(_moves);
    final carry = _carry;
    _moves.clear();
    _carry = const {};
    for (final MapEntry(key: position, value: move) in moves.entries) {
      if (!position.hasContentDimensions) continue;
      final motion = carry[position];
      final target = clampDouble(
        (motion?.target ?? move.from) + move.delta,
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      // No frame has shown the jump yet: back to where it was, then glide.
      position.jumpTo(move.from);
      if (target == move.from) continue;
      final next = motion ?? _Motion();
      // A notch that can't move the end (the list is at it) doesn't
      // restart the curve, so it never slows the glide down.
      if (motion == null || target != motion.target) {
        next.aim(from: move.from, to: target, at: _at);
      }
      position.beginActivity(_Glide(position, next));
    }
  }

  @override
  Widget build(BuildContext context) => !SmoothWheel.enabled
      ? widget.child
      : Listener(
          onPointerSignal: _onSignal,
          child: NotificationListener<ScrollUpdateNotification>(
            onNotification: _onScroll,
            child: widget.child,
          ),
        );
}

/// One list's glide: a curve in time from where it was shown to [target].
/// It outlives the scroll activity that drives it, because Flutter ends
/// that activity on every notch, and the next notch continues the curve's
/// speed.
class _Motion {
  double target = 0;

  double _from = 0;
  Cubic _curve = const Cubic(0, 0, 1, 1);
  Duration _length = SmoothWheel.longest;

  /// When the curve starts, on the frame clock; null until its first
  /// frame, for a glide from rest.
  Duration? _start;

  /// The time of the frame last shown, on the frame clock.
  Duration? shown;

  /// The device's times of the last notches, newest first.
  final _notches = <Duration>[];

  /// Firefox's `stopDecelerationWeighting` and `currentVelocityWeighting`.
  static const _stopEase = 0.4;
  static const _keepSpeed = 0.25;

  bool get _moving => _start != null && shown != null;

  /// A new end: from where the list is shown, at its current speed.
  void aim({required double from, required double to, required Duration at}) {
    final speed = _moving ? velocityAt(shown!) : 0.0;
    _length = _lengthFor(at);
    _from = from;
    target = to;
    _start = _moving ? shown : null;
    final distance = to - from;
    if (speed == 0 || distance == 0) {
      _curve = const Cubic(0, 0, 1 - _stopEase, 1);
    } else {
      // The curve's first handle points along the current speed, so the
      // glide goes on at it: no jump in speed between notches.
      final seconds = _length.inMicroseconds / Duration.microsecondsPerSecond;
      final slope = speed * seconds / distance;
      final norm = math.sqrt(1 + slope * slope);
      _curve = Cubic(
        _keepSpeed / norm,
        _keepSpeed * slope / norm,
        1 - _stopEase,
        1,
      );
    }
  }

  /// Twice the time between the last notches (the mean of the last three
  /// gaps), from [SmoothWheel.shortest] to [SmoothWheel.longest]. A glide
  /// from rest counts as slow notches (the longest).
  Duration _lengthFor(Duration at) {
    if (!_moving) _notches.clear();
    if (_notches.isEmpty) {
      final gap = SmoothWheel.longest * (1 / SmoothWheel.intervalRatio);
      _notches.addAll([at - gap, at - gap * 2, at - gap * 3]);
    }
    final gap = (at - _notches.last) * (1 / 3);
    _notches
      ..insert(0, at)
      ..removeLast();
    final length = gap * SmoothWheel.intervalRatio;
    if (length < SmoothWheel.shortest) return SmoothWheel.shortest;
    if (length > SmoothWheel.longest) return SmoothWheel.longest;
    return length;
  }

  double _progress(Duration time) {
    final start = _start;
    if (start == null) return 0;
    return clampDouble(
      (time - start).inMicroseconds / _length.inMicroseconds,
      0,
      1,
    );
  }

  double positionAt(Duration time) =>
      _from + (target - _from) * _curve.transform(_progress(time));

  /// Pixels per second at [time].
  double velocityAt(Duration time) {
    final s = _progress(time);
    if (s >= 1) return 0;
    const h = 1e-3;
    final a = math.max(0.0, s - h);
    final b = math.min(1.0, s + h);
    final seconds = _length.inMicroseconds / Duration.microsecondsPerSecond;
    return (target - _from) *
        (_curve.transform(b) - _curve.transform(a)) /
        ((b - a) * seconds);
  }

  /// The frame at [time]: where the list goes, and whether it's there.
  (double, bool) frame(Duration time, Duration interval) {
    // From rest the first frame is one frame into the curve, so it moves.
    _start ??= time - interval;
    shown = time;
    final done = _progress(time) >= 1;
    return (done ? target : positionAt(time), done);
  }
}

/// A list gliding along its [motion]. Unlike Flutter's animations it
/// doesn't block the pointer, so hover keeps working while it moves. A
/// drag, a click on the scroll bar or a key replaces it.
class _Glide extends ScrollActivity {
  _Glide(ScrollPositionWithSingleContext position, this.motion)
    : position = position,
      super(position) {
    live[position] = this;
    _ticker = position.context.vsync.createTicker(_tick)..start();
  }

  /// The glides under way, by list.
  static final live = <ScrollPosition, _Glide>{};

  /// A frame's length when nothing has measured one yet.
  static const _frame = Duration(microseconds: 16667);

  final ScrollPositionWithSingleContext position;
  final _Motion motion;
  late final Ticker _ticker;
  Duration? _last;

  void _tick(Duration _) {
    final now = SchedulerBinding.instance.currentFrameTimeStamp;
    final last = _last;
    final interval = last == null || now <= last ? _frame : now - last;
    _last = now;
    final (to, done) = motion.frame(now, interval);
    final goal = clampDouble(
      to,
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (goal != position.pixels && delegate.setPixels(goal) != 0) {
      delegate.goBallistic(0); // Ran into an end.
      return;
    }
    // Settles a page view on its page, else just stops.
    if (done) delegate.goBallistic(0);
  }

  @override
  bool get shouldIgnorePointer => false;

  @override
  bool get isScrolling => true;

  @override
  double get velocity {
    final shown = motion.shown;
    return shown == null ? 0 : motion.velocityAt(shown);
  }

  @override
  void dispose() {
    if (identical(live[position], this)) live.remove(position);
    _ticker.dispose();
    super.dispose();
  }
}
