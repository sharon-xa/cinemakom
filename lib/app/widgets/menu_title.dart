import 'package:material_ui/material_ui.dart';

import '../theme/marquee_colors.dart';
import '../theme/marquee_text.dart';

/// What a menu is about, over its rows (DESIGN.md §5): smaller and dimmer
/// than they are, with a line under it, so it never reads as one more thing
/// to tap. [gutter] is the rows' own start padding.
class MenuTitle extends StatelessWidget {
  const MenuTitle(this.title, {super.key, required this.gutter});

  final String title;
  final double gutter;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.only(bottom: MarqueeSpace.xs),
    child: DecoratedBox(
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: MarqueeColors.velvet)),
      ),
      child: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(
          gutter,
          0,
          gutter,
          MarqueeSpace.m,
        ),
        child: Semantics(
          header: true,
          child: Text(
            title,
            style: MarqueeText.of(context).label
                .copyWith(color: MarqueeColors.dust),
          ),
        ),
      ),
    ),
  );
}
