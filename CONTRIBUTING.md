# Contributing to Cinemakom

Bug reports and pull requests are welcome. To report a bug, see [Help](README.md#help) in the README.

## Before you send code

- Read [`AGENTS.md`](AGENTS.md) and the doc for the area you're changing (see [Documentation](#documentation)).
- Make `fvm flutter analyze` and `fvm flutter test` pass.
- Put every new string in both `lib/app/l10n/app_en.arb` and `app_ar.arb`, and check the screen in Arabic (right to left).
- Keep to the product rules: no ratings, no censorship, and no features that need a Shabakaty login.

## Building from source

### Requirements
- [fvm](https://fvm.app). The project is pinned to **Flutter 3.50.2** (Dart 3.14.2) in `.fvmrc`, so always run `fvm flutter`, not `flutter`.
- **Linux:** `clang cmake ninja-build pkg-config`, GTK 3 headers and libmpv (on Debian/Ubuntu: `libgtk-3-dev libmpv-dev`). Building the AppImage needs only Docker.
- **Android:** the Android SDK and JDK 17 or newer.
- **Windows:** Visual Studio 2022 with the "Desktop development with C++" workload.

### Run
```bash
fvm install                  # installs the pinned Flutter
fvm flutter pub get          # also generates the localization classes
fvm flutter run -d linux     # the quickest way to see the app
fvm flutter run -d linux --dart-define=CINEMAKOM_TV=true   # the TV interface in a 960×540 window: arrows, Enter = OK, Esc = Back
fvm flutter run -d <android-device-id>                     # `fvm flutter devices` lists them
```
The Android emulator shows no video at all, so test playback on a real device.

### Check
```bash
fvm flutter analyze          # must be clean
fvm flutter test             # unit and widget tests (no network)
fvm dart run tool/api_contract_check.dart   # does the live API still behave as docs/API.md says?
```
The `integration_test/` folder has live end-to-end tests (the player, downloads, the TV interface, screenshots and frame-time checks on a device). [`AGENTS.md`](AGENTS.md#commands) lists how to run each one.

### Release builds
```bash
fvm flutter build apk --release --split-per-abi   # APKs in build/app/outputs/flutter-apk/
tool/build_all.sh                                  # Android APKs and the Linux AppImage into dist/<git describe>/
```
Before a release, set the version in `pubspec.yaml`, write `docs/releases/v<version>.md` (the release's notes, English and Arabic), add the version to the Linux [metainfo](linux/packaging/io.github.sharon_xa.cinemakom.metainfo.xml), and run the release workflow by hand once: it builds every file, updates the last release to the new one on Windows (`tool/update_test.py`, which also runs on Linux) and publishes nothing.

Then push a `v<version>-rc.1` tag and check that pre-release: published releases are immutable, so a mistake in the final one needs a new version. The website and the install command ignore pre-releases.

Pushing a `v*` tag runs [the release workflow](.github/workflows/release.yml): it runs analyze and tests, then builds Android, Linux and Windows and publishes a GitHub release. Release APKs are signed with one permanent key. Locally, `android/key.properties` (gitignored) points to it. Without that file, a local build falls back to the debug key, which can't install over an official release.

## How it's built

Flutter, with [Riverpod](https://riverpod.dev) for state, [go_router](https://pub.dev/packages/go_router), [dio](https://pub.dev/packages/dio), [drift](https://drift.simonbinder.eu) (SQLite) and [background_downloader](https://pub.dev/packages/background_downloader). Video plays through **ExoPlayer** on Android (mpv stuttered on 4K there) and **[media_kit](https://github.com/media-kit/media-kit) (mpv)** on desktop, both behind one `PlayerEngine` interface.

```
lib/
  app/        shell, routing, theme, shared widgets, translations (ARB)
  core/       network (the only place that builds URLs and headers), storage, player engines, downloads, platform
  data/       models, tolerant JSON parsers, paging, repositories
  features/   phone, tablet and desktop screens: home, search, details, player, library, downloads, settings…
  tv/         the separate Android TV interface (focus system, screens, player)
test/         unit and widget tests, with fixtures captured from the real API
integration_test/   live end-to-end, screenshot and performance tests
tool/         API contract check, fixture capture, logo and icon generator, release build script
```

The API is undocumented and its JSON is inconsistent (the same field comes under different names), so parsing is hand-written and skips bad items instead of failing.

## Documentation

| File | What's in it |
|---|---|
| [`AGENTS.md`](AGENTS.md) | Rules for contributors (human or AI). **Read it first** |
| [`docs/API.md`](docs/API.md) | The reverse-engineered Cinemana API: endpoints, headers, parameters, limits, quirks |
| [`docs/DESIGN.md`](docs/DESIGN.md) | The "Marquee" design system: colours, type, components, screen layouts, logo |
| [`docs/PLAN.md`](docs/PLAN.md) | Architecture, the feature list and what's done |
| [`docs/PLAYER.md`](docs/PLAYER.md) | The player: architecture, features, measurements |
| [`docs/TV.md`](docs/TV.md) | The Android TV interface and its focus rules |
| [`docs/DOWNLOADS.md`](docs/DOWNLOADS.md) | How downloads stay reliable (pause, resume, expired links, recovery) |
