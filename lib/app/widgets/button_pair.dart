import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/marquee_colors.dart';
import '../theme/marquee_text.dart';

/// Two pill buttons that belong together (DESIGN.md §5): always the same
/// size and filling [width], side by side when both [labels] fit on a line,
/// else one above the other. Two widths at one edge looked bad (owner,
/// 2026-12-12).
class ButtonPair extends StatelessWidget {
  const ButtonPair({
    super.key,
    required this.width,
    required this.labels,
    required this.first,
    required this.second,
    this.hasIcons = false,
    this.secondOnTop = false,
  });

  /// The widest a pair gets: beyond it the buttons look empty.
  static const double maxWidth = 400;

  static const double iconSize = 18;

  /// What both buttons must use, so they come out the same size.
  static const style = ButtonStyle(
    minimumSize: WidgetStatePropertyAll(Size(64, 48)),
    padding: WidgetStatePropertyAll(
      EdgeInsetsDirectional.symmetric(
        horizontal: _padding,
        vertical: MarqueeSpace.s,
      ),
    ),
  );

  static const double _padding = MarqueeSpace.l;

  final double width;
  final List<String> labels;
  final Widget first;
  final Widget second;

  /// Both buttons start with an icon of [iconSize].
  final bool hasIcons;

  /// Stacked, [second] comes first: a dialog's primary button.
  final bool secondOnTop;

  bool _fits(BuildContext context) {
    final style = MarqueeText.of(context).label;
    var longest = 0.0;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      longest = math.max(longest, painter.width);
      painter.dispose();
    }
    final icon = hasIcons ? iconSize + MarqueeSpace.s : 0;
    // 4 dp spare, so a label never wraps on a rounded width.
    return longest + icon + 2 * _padding + MarqueeSpace.xs <=
        (width - MarqueeSpace.m) / 2;
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: _fits(context)
        ? Row(
            spacing: MarqueeSpace.m,
            children: [
              Expanded(child: first),
              Expanded(child: second),
            ],
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: MarqueeSpace.s,
            children: secondOnTop ? [second, first] : [first, second],
          ),
  );
}
