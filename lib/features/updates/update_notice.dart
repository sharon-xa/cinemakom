import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/l10n/app_localizations.dart';
import '../../app/theme/marquee_colors.dart';
import '../../app/theme/marquee_text.dart';
import 'update_flow.dart';
import 'update_providers.dart';

/// The line over Home's hero when a newer version is out (phones, tablets
/// and desktop): Update opens the website, ✕ hides it until the next one.
/// Nothing, without room, when there's none.
class UpdateNotice extends ConsumerWidget {
  const UpdateNotice({super.key, required this.gutter});

  final double gutter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final update = ref.watch(appUpdateProvider);
    if (update == null || update.hidden) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        gutter,
        0,
        gutter,
        MarqueeSpace.l,
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: MarqueeSpace.measure),
          child: Material(
            color: MarqueeColors.booth,
            borderRadius: const BorderRadius.all(MarqueeRadius.card),
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                MarqueeSpace.l,
                MarqueeSpace.xs,
                MarqueeSpace.xs,
                MarqueeSpace.xs,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.updateAvailable(update.version),
                      style: MarqueeText.of(context).label,
                    ),
                  ),
                  const SizedBox(width: MarqueeSpace.s),
                  TextButton(
                    onPressed: () => unawaited(openUpdatePage(context)),
                    child: Text(l10n.updateGet),
                  ),
                  IconButton(
                    tooltip: l10n.updateHide,
                    onPressed: () =>
                        unawaited(ref.read(appUpdateProvider.notifier).hide()),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
