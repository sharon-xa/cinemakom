import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show AppLifecycleListener;

import '../../core/diagnostics/event_log.dart';
import '../../core/network/app_site.dart';
import '../../core/storage/preferences.dart';
import '../settings/report_flow.dart';

// "Cinemakom 3.1.0 is out": the app asks cinemakom.com for the latest version
// at most once a day, and only says so. It never downloads or installs
// anything. Shared by the phone, desktop and TV UIs.

/// Asks the website for the latest release's tag. Tests override it.
final latestTagProvider = Provider<Future<String?> Function()>(
  (ref) => AppSite.latestTag,
);

/// A newer version than the one installed.
typedef AppUpdate = ({
  String version,

  /// Home's notice was closed for this version; Settings still shows it.
  bool hidden,
});

/// The newer version, or `null`: none, not known yet, or the check is off.
final appUpdateProvider = NotifierProvider<AppUpdateNotifier, AppUpdate?>(
  AppUpdateNotifier.new,
);

class AppUpdateNotifier extends Notifier<AppUpdate?> {
  /// Between two answers.
  static const every = Duration(days: 1);

  /// Between two tries, when there was no answer.
  static const retryAfter = Duration(hours: 1);

  DateTime? _tried;
  ReleaseVersion? _installed;

  PreferenceStore get _store => ref.read(preferenceStoreProvider).requireValue;

  @override
  AppUpdate? build() {
    final on = ref.watch(settingsProvider.select((s) => s.checkForUpdates));
    _installed = ReleaseVersion.tryParse(
      ref.watch(bugReportInfoProvider).value?.version.split(' ').first,
    );
    if (!on || _installed == null) return null;
    // A TV or a computer can keep the app open for days.
    final life = AppLifecycleListener(onResume: () => unawaited(check()));
    ref.onDispose(life.dispose);
    unawaited(Future.microtask(check));
    return _known();
  }

  /// What the last answer says, about the version installed now.
  AppUpdate? _known() {
    final latest = ReleaseVersion.tryParse(
      _store.getString(PreferenceKeys.latestVersion),
    );
    final installed = _installed;
    if (latest == null || installed == null || !latest.isAfter(installed)) {
      return null;
    }
    return (
      version: '$latest',
      hidden: _store.getString(PreferenceKeys.hiddenVersion) == '$latest',
    );
  }

  /// Asks, if it's time. Without an answer nothing changes.
  Future<void> check() async {
    if (!ref.mounted || _installed == null) return;
    final now = DateTime.now();
    if (_within(_tried, now, retryAfter)) return;
    final checked = _store.getInt(PreferenceKeys.versionCheckedAt);
    if (checked != null &&
        _within(DateTime.fromMillisecondsSinceEpoch(checked), now, every)) {
      return;
    }
    _tried = now;
    final latest = ReleaseVersion.tryParse(await ref.read(latestTagProvider)());
    if (!ref.mounted) return;
    if (latest == null) {
      logEvent('update', "couldn't read the latest version");
      return;
    }
    logEvent('update', 'latest $latest, installed $_installed');
    await _store.setString(PreferenceKeys.latestVersion, '$latest');
    await _store.setInt(
      PreferenceKeys.versionCheckedAt,
      now.millisecondsSinceEpoch,
    );
    if (!ref.mounted || !ref.read(settingsProvider).checkForUpdates) return;
    state = _known();
  }

  /// A time after [now] (the clock was set back) doesn't count.
  static bool _within(DateTime? time, DateTime now, Duration limit) {
    if (time == null) return false;
    final age = now.difference(time);
    return !age.isNegative && age < limit;
  }

  /// Closes Home's notice until the next version.
  Future<void> hide() async {
    final update = state;
    if (update == null) return;
    state = (version: update.version, hidden: true);
    logEvent('update', '${update.version} hidden');
    await _store.setString(PreferenceKeys.hiddenVersion, update.version);
  }
}

/// `3.0.2`, as release tags and the app's own version write it. Anything else
/// (a pre-release, a broken answer) isn't one, so it's never shown.
class ReleaseVersion {
  const ReleaseVersion(this.major, this.minor, this.patch);

  final int major;
  final int minor;
  final int patch;

  static final _form = RegExp(r'^v?(\d{1,4})\.(\d{1,4})\.(\d{1,4})$');

  static ReleaseVersion? tryParse(String? text) {
    final m = _form.firstMatch(text ?? '');
    if (m == null) return null;
    return ReleaseVersion(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  }

  bool isAfter(ReleaseVersion other) {
    if (major != other.major) return major > other.major;
    if (minor != other.minor) return minor > other.minor;
    return patch > other.patch;
  }

  @override
  String toString() => '$major.$minor.$patch';
}
