import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/l10n/app_localizations.dart';
import '../../app/theme/marquee_colors.dart';
import '../../app/widgets/media_text.dart';
import '../../core/network/app_site.dart';
import '../../features/updates/update_providers.dart';
import '../focus/tv_panel.dart';
import '../focus/tv_zone.dart';
import '../theme/tv_space.dart';
import '../theme/tv_text.dart';
import 'tv_button.dart';

/// The line under Home's hero when a newer version is out, zone [order]: how
/// to get it, and Hide until the next one. Nothing, without room, when
/// there's none.
class TvUpdateNotice extends ConsumerWidget {
  const TvUpdateNotice({super.key, required this.order});

  final int order;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final update = ref.watch(appUpdateProvider);
    if (update == null || update.hidden) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        TvSpace.safeH,
        0,
        TvSpace.safeH,
        26,
      ),
      child: TvZone.row(
        order: order,
        keyline: 0,
        // The hero stays in view over it.
        withTop: true,
        child: Row(
          children: [
            Flexible(
              child: Text(
                l10n.updateAvailable(update.version),
                style: MarqueeTvText.of(context).body,
              ),
            ),
            const SizedBox(width: 24),
            TvButton(
              index: 0,
              label: l10n.updateGet,
              onSelect: () =>
                  unawaited(showTvUpdatePanel(context, update.version)),
            ),
            const SizedBox(width: 14),
            TvButton(
              index: 1,
              label: l10n.tvUpdateHide,
              onSelect: () =>
                  unawaited(ref.read(appUpdateProvider.notifier).hide()),
            ),
          ],
        ),
      ),
    );
  }
}

/// How to update on a TV: the address to type in the Downloader app or the
/// browser, and that nothing is lost.
Future<void> showTvUpdatePanel(BuildContext context, String version) =>
    showTvSidePanel<void>(
      context,
      width: 480,
      builder: (context, scroll) {
        final l10n = AppLocalizations.of(context);
        final text = MarqueeTvText.of(context);
        final title = l10n.updateAvailable(version);
        final line = text.body.copyWith(color: MarqueeColors.creamSoft);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // OK stays on screen however much room the text takes.
            Expanded(
              child: SingleChildScrollView(
                controller: scroll,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      text.arabic ? title : title.toUpperCase(),
                      style: text.panelTitle,
                    ),
                    const SizedBox(height: 20),
                    Text(l10n.tvUpdateHow, style: line),
                    const SizedBox(height: 14),
                    // On one line: it's typed letter by letter.
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        context.isolate(AppSite.tvAddress),
                        style: text.panelTitle,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text(l10n.tvUpdateKeeps, style: line),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            TvZone.column(
              order: 0,
              initial: true,
              keyline: 0,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TvButton(
                  index: 0,
                  label: l10n.tvOk,
                  onSelect: () => Navigator.of(context).pop(),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(l10n.tvBackCloses, style: text.caption),
          ],
        );
      },
    );
