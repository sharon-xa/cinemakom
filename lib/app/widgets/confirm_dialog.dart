import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/marquee_colors.dart';
import '../theme/marquee_text.dart';
import 'button_pair.dart';

/// Asks before something that can't be undone (DESIGN.md §5): the short
/// question ([title]), what it is about ([subject], a download's name) and
/// what happens to it ([message]), then a way out ([keep], secondary) and the
/// button that does it ([action], primary). True only when [action] was
/// pressed. A list of things to do or pick from is `showChoicePicker`
/// instead.
Future<bool> showConfirm(
  BuildContext context, {
  required String title,
  String? subject,
  String? message,
  required String action,
  required String keep,
}) async {
  final sure = await showDialog<bool>(
    context: context,
    builder: (context) {
      final text = MarqueeText.of(context);
      final width = math.min(
        MediaQuery.sizeOf(context).width - 2 * MarqueeSpace.xl,
        ButtonPair.maxWidth,
      );
      return AlertDialog(
        insetPadding: const EdgeInsets.all(MarqueeSpace.xl),
        constraints: BoxConstraints.tightFor(width: width),
        // Padded inside instead: AlertDialog narrows these two with large
        // text but not the buttons', which then stop lining up.
        titlePadding: EdgeInsets.zero,
        contentPadding: EdgeInsets.zero,
        actionsPadding: const EdgeInsets.all(MarqueeSpace.xxl),
        title: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(
            MarqueeSpace.xxl,
            MarqueeSpace.xxl,
            MarqueeSpace.xxl,
            0,
          ),
          child: Text(title),
        ),
        content: subject == null && message == null
            ? null
            : SingleChildScrollView(
                padding: const EdgeInsetsDirectional.fromSTEB(
                  MarqueeSpace.xxl,
                  MarqueeSpace.s,
                  MarqueeSpace.xxl,
                  0,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: MarqueeSpace.xs,
                  children: [
                    if (subject != null)
                      Text(
                        subject,
                        style: text.body.copyWith(color: MarqueeColors.cream),
                      ),
                    if (message != null) Text(message, style: text.body),
                  ],
                ),
              ),
        actions: [
          ButtonPair(
            width: width - 2 * MarqueeSpace.xxl,
            labels: [keep, action],
            secondOnTop: true,
            first: OutlinedButton(
              style: ButtonPair.style,
              onPressed: () => Navigator.pop(context, false),
              child: Text(keep, textAlign: TextAlign.center),
            ),
            second: FilledButton(
              style: ButtonPair.style,
              onPressed: () => Navigator.pop(context, true),
              child: Text(action, textAlign: TextAlign.center),
            ),
          ),
        ],
      );
    },
  );
  return sure ?? false;
}
