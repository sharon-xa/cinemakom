import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/marquee_colors.dart';
import '../theme/marquee_text.dart';
import 'pressable.dart';

/// One weight, selected or not: a bolder label is wider, so every tap
/// resized the control (owner, 2026-12-12). Colour and fill show it.
TextStyle _labelStyle(MarqueeText text, {required bool lit}) => text.label
    .copyWith(
      fontSize: 13,
      color: lit ? MarqueeColors.cream : MarqueeColors.dust,
    )
    .withWeight(FontWeight.w500);

/// A segmented control (DESIGN.md §5): `booth` track, the selected segment
/// a `boothRaised` pill. Its labels shrink when they don't fit (large text
/// sizes).
class Segmented<T> extends StatelessWidget {
  const Segmented({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
    this.maxWidth,
  });

  /// Null: as small as its labels. Otherwise equal segments across the
  /// room there is, up to this.
  final double? maxWidth;

  final List<(T, String)> segments;
  final T selected;
  final ValueChanged<T> onChanged;

  static const double _segmentPadding = 14;
  static const double _trackPadding = 4;

  @override
  Widget build(BuildContext context) {
    final maxWidth = this.maxWidth;
    if (maxWidth == null) {
      return FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.centerStart,
        child: _track(context, MediaQuery.textScalerOf(context)),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final width = math.min(box.maxWidth, maxWidth);
        return SizedBox(
          width: width,
          child: _track(
            context,
            _fittingScaler(
              context,
              (width - 2 * _trackPadding) / segments.length -
                  2 * _segmentPadding,
            ),
            equal: true,
          ),
        );
      },
    );
  }

  /// The text size at which every label fits in [room]: one size for all,
  /// and the control keeps its height as a target.
  TextScaler _fittingScaler(BuildContext context, double room) {
    final scaler = MediaQuery.textScalerOf(context);
    // As drawn: a Text inherits the rest, its letter spacing among it, from
    // the segment's Material.
    final style = Theme.of(context).textTheme.bodyMedium!
        .merge(_labelStyle(MarqueeText.of(context), lit: true));
    var fit = 1.0;
    for (final (_, label) in segments) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: Directionality.of(context),
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      // The space between letters doesn't scale with the text.
      final gaps = (style.letterSpacing ?? 0) * label.length;
      // 1 dp spare, so rounding never cuts a label.
      if (painter.width > room) {
        fit = math.min(fit, (room - 1 - gaps) / (painter.width - gaps));
      }
      painter.dispose();
    }
    if (fit == 1) return scaler;
    final size = style.fontSize!;
    return TextScaler.linear(scaler.scale(size) / size * math.max(fit, 0.1));
  }

  Widget _track(BuildContext context, TextScaler scaler, {bool equal = false}) {
    final text = MarqueeText.of(context);
    return Container(
      height: 40,
      padding: const EdgeInsets.all(_trackPadding),
      decoration: const ShapeDecoration(
        color: MarqueeColors.booth,
        shape: StadiumBorder(),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (value, label) in segments)
            Flexible(
              flex: equal ? 1 : 0,
              fit: equal ? FlexFit.tight : FlexFit.loose,
              child: Semantics(
                inMutuallyExclusiveGroup: true,
                selected: value == selected,
                button: true,
                child: Material(
                  color: value == selected
                      ? MarqueeColors.boothRaised
                      : Colors.transparent,
                  shape: const StadiumBorder(),
                  clipBehavior: Clip.antiAlias,
                  child: Pressable(
                    onTap: () => onChanged(value),
                    borderRadius: pillRadius,
                    ownNode: false,
                    // Hover lights the label; a press lifts the pill
                    // (docs/DESKTOP.md §4).
                    builder: (context, s) => StateLayer(
                      states: s,
                      borderRadius: pillRadius,
                      hoverColor: Colors.transparent,
                      pressColor: value == selected
                          ? MarqueeColors.velvet
                          : MarqueeColors.boothRaised,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.symmetric(
                          horizontal: _segmentPadding,
                        ),
                        child: Center(
                          widthFactor: 1,
                          child: Text(
                            label,
                            maxLines: 1,
                            softWrap: false,
                            textScaler: scaler,
                            style: _labelStyle(
                              text,
                              lit: value == selected || s.hovered,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A filter chip (DESIGN.md §5).
class FilterPill extends StatelessWidget {
  const FilterPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final text = MarqueeText.of(context);
    return Semantics(
      selected: selected,
      button: true,
      // excludeSemantics drops the ink well's tap: give it back here.
      onTap: onTap,
      excludeSemantics: true,
      label: label,
      child: Pressable(
        onTap: onTap,
        borderRadius: pillRadius,
        surface: (context, s, child) => Material(
          color: selected ? MarqueeColors.boothRaised : Colors.transparent,
          shape: StadiumBorder(
            side: chipBorder(
              s,
              selected ? MarqueeColors.velvetStrong : MarqueeColors.velvet,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          animationDuration: stateDuration(context),
          child: child,
        ),
        builder: (context, s) => StateLayer(
          states: s,
          borderRadius: pillRadius,
          hoverColor: selected
              ? MarqueeColors.boothRaised
              : MarqueeColors.booth,
          pressColor: selected
              ? MarqueeColors.velvet
              : MarqueeColors.boothRaised,
          focusRing: false,
          // Sized to its label, also inside a stretching Column or Wrap.
          child: Container(
            height: 36,
            padding: const EdgeInsetsDirectional.symmetric(horizontal: 14),
            child: Center(
              widthFactor: 1,
              child: Text(label, style: _labelStyle(text, lit: selected)),
            ),
          ),
        ),
      ),
    );
  }
}
