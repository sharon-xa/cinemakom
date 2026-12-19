import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/l10n/app_localizations.dart';
import '../../app/widgets/media_text.dart';
import '../../core/network/app_site.dart';
import '../../core/platform/platform_info.dart';

/// Opens the website's page for this device in the browser; if nothing can,
/// says the address. The TV shows it instead (`showTvUpdatePanel`).
Future<void> openUpdatePage(BuildContext context) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final fallback = l10n.updateNoBrowser(context.isolate(AppSite.host));
  final arabic = context.isArabicUi;
  final page = isDesktop
      ? AppSite.computerPage(arabic: arabic)
      : AppSite.androidPage(arabic: arabic);
  var opened = false;
  try {
    opened = await launchUrl(page, mode: LaunchMode.externalApplication);
  } on Exception {
    opened = false;
  }
  if (!opened) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(fallback)));
  }
}
