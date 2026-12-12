import 'package:material_ui/material_ui.dart';

import '../theme/marquee_colors.dart';
import '../theme/marquee_text.dart';

/// Asks before something that can't be undone (DESIGN.md §5): the question,
/// then a way out ([keep], secondary) and the button that does it
/// ([action], primary). True only when [action] was pressed. A list of
/// things to do or pick from is `showChoicePicker` instead.
Future<bool> showConfirm(
  BuildContext context, {
  required String title,
  String? message,
  required String action,
  required String keep,
}) async {
  final text = MarqueeText.of(context);
  final sure = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: message == null ? null : Text(message, style: text.body),
      // Between the buttons when they don't fit side by side.
      actionsOverflowButtonSpacing: MarqueeSpace.s,
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(keep),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return sure ?? false;
}
