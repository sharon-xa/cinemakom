import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/network/reachability_providers.dart';
import '../core/platform/keep_awake.dart';
import '../core/platform/orientation.dart';
import '../core/storage/preferences.dart';
import '../data/models/download.dart';
import '../data/repositories/downloads_repository.dart';
import '../features/downloads/background_hint.dart';
import '../features/downloads/download_flow.dart' show buildDownloadNotices;
import 'l10n/app_localizations.dart';
import 'router.dart';
import 'shell/mouse_back.dart';
import 'splash_screen.dart';
import 'widgets/frame_rate_hud.dart';
import 'widgets/smooth_wheel.dart';
import 'theme/marquee_theme.dart';

const _localizationsDelegates = [
  AppLocalizations.delegate,
  GlobalMaterialLocalizations.delegate,
  GlobalWidgetsLocalizations.delegate,
  GlobalCupertinoLocalizations.delegate,
];

/// The root widget. Shows the splash until startup has finished, then the
/// router. The UI language (and with it the text direction) comes from the
/// settings, so changing it in Settings switches the whole app live.
class CinemakomApp extends ConsumerWidget {
  const CinemakomApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(connectionWatchProvider);
    final startup = ref.watch(appStartupProvider);
    if (!startup.hasValue) {
      // Before the settings load, the language is unknown: follow the device.
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: _localizationsDelegates,
        theme: buildMarqueeTheme(arabic: false),
        home: SplashScreen(
          onRetry: startup.hasError
              ? () => ref
                  ..invalidate(preferenceStoreProvider)
                  ..invalidate(appStartupProvider)
              : null,
        ),
      );
    }

    final language = ref.watch(
      settingsProvider.select((s) => s.effectiveLanguage),
    );
    final showFrameRate = ref.watch(
      settingsProvider.select((s) => s.showFrameRate),
    );
    return _BrowseOrientation(
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
        locale: language.locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: _localizationsDelegates,
        // The one and only theme (docs/DESIGN.md). Arabic only drops tracking.
        theme: buildMarqueeTheme(arabic: language == AppLanguage.arabic),
        routerConfig: ref.watch(routerProvider),
        builder: (context, child) => _Downloads(
          child: MouseBackButton(
            // The router's own Back, as Android's: a dialog first, then the
            // tab's page. Not the binding's, which quits at the first page.
            onBack: () => ref.read(routerProvider).routerDelegate.popRoute(),
            // Every page and dialog: the mouse wheel glides. Over them,
            // the frame rate when Settings asks for it.
            child: FrameRateHud(
              show: showFrameRate,
              child: SmoothWheel(child: child!),
            ),
          ),
        ),
      ),
    );
  }
}

/// Starts the downloads engine once (it catches up with downloads that ran
/// while the app was closed) and keeps its notification texts in the UI
/// language.
class _Downloads extends ConsumerStatefulWidget {
  const _Downloads({required this.child});

  final Widget child;

  @override
  ConsumerState<_Downloads> createState() => _DownloadsState();
}

class _DownloadsState extends ConsumerState<_Downloads>
    with WidgetsBindingObserver {
  Locale? _locale;
  StreamSubscription<String>? _tapsSub;
  StreamSubscription<void>? _waitedSub;
  var _behind = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tapsSub = ref
        .read(downloadsRepositoryProvider)
        .notificationTaps
        .listen((videoId) => unawaited(_openTapped(videoId)));
    _waitedSub = ref.read(downloadsRepositoryProvider).waitedBehind.listen((_) {
      if (mounted) unawaited(ref.read(backgroundHintProvider.notifier).due());
    });
  }

  /// A finished episode (its own notification or its series' card, which
  /// carries an episode's) opens the series' downloads, over Downloads; the
  /// rest open Downloads, where their row is.
  Future<void> _openTapped(String videoId) async {
    final d = await ref.read(downloadsRepositoryProvider).get(videoId);
    if (!mounted) return;
    ref
        .read(routerProvider)
        .go(
          d != null && d.isEpisode && d.status == DownloadStatus.complete
              ? AppRoutes.savedSeries(d.titleId)
              : AppRoutes.downloads,
        );
  }

  @override
  void dispose() {
    _tapsSub?.cancel();
    _waitedSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Not the notification shade over the app, which is only `inactive`
    if (state == AppLifecycleState.paused) _behind = true;
    if (state == AppLifecycleState.resumed) {
      final downloads = ref.read(downloadsRepositoryProvider);
      if (_behind) downloads.cameToFront();
      _behind = false;
      unawaited(downloads.reconcile());
      // Maybe back from App info
      unawaited(ref.read(backgroundHintProvider.notifier).check());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final locale = Localizations.localeOf(context);
    if (locale == _locale) return;
    final first = _locale == null;
    _locale = locale;
    final l10n = AppLocalizations.of(context);
    final notices = buildDownloadNotices(l10n);
    final downloads = ref.read(downloadsRepositoryProvider);
    unawaited(first ? downloads.start(notices) : downloads.setNotices(notices));
  }

  @override
  Widget build(BuildContext context) {
    // Windows only (docs/DOWNLOADS.md decision 20).
    if (ref.watch(downloadsKeepAwakeProvider) case final awake?) {
      ref.listen(
        downloadsProvider.select(
          (rows) => (rows.value ?? const []).any(
            (d) =>
                d.status == DownloadStatus.running ||
                d.status == DownloadStatus.checking,
          ),
        ),
        (_, active) => awake.downloading(active),
      );
    }
    return widget.child;
  }
}

/// Applies the Settings screen-rotation choice on start and when it changes
/// (DESIGN.md §8). The player sets landscape itself and restores this.
class _BrowseOrientation extends ConsumerStatefulWidget {
  const _BrowseOrientation({required this.child});

  final Widget child;

  @override
  ConsumerState<_BrowseOrientation> createState() => _BrowseOrientationState();
}

class _BrowseOrientationState extends ConsumerState<_BrowseOrientation> {
  @override
  void initState() {
    super.initState();
    setBrowseOrientation(ref.read(settingsProvider).screenRotation);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      settingsProvider.select((s) => s.screenRotation),
      (_, rotation) => setBrowseOrientation(rotation),
    );
    return widget.child;
  }
}
