# Crash reports

**Status: a plan (2026-12-24), its four decisions made by the owner the same day (§2). The trial (C1) ran the same day on emulators and passed, with two checks left for real devices (§6.1). Nothing is built in the app, no account exists, nothing is sent.**

Why: a user's app closed 2–3 seconds after opening and we never learned the cause. We had no device, no Android version and no log. The people who use the app can't help us look, so the app has to tell us itself, with at most one tap from them.

## 1. In short

- The app catches every kind of crash with **Sentry's SDK** (free plan). It starts from native Android code, before Flutter and before any plugin.
- Reports go to **`reports.cinemakom.com`, a small relay of ours** (a Cloudflare Worker, free plan). It removes everything that isn't on a fixed list, limits spam, and passes the rest to Sentry. Sentry groups the crashes and emails the owner about new ones.
- Reports are **sent automatically, with an off switch**.
- After **two bad starts in a row**, the third opens a plain recovery screen instead of the app: what happened, **Send report**, **Try again**.
- Our own code covers what Sentry doesn't: the last startup step, the recovery screen, low-memory kills, and the list of what may be sent.

## 2. Decisions (the owner, 2026-12-24)

1. **Reports go to Sentry, behind our relay** (§4). Not chosen: only our own server (more private, but we'd write and maintain the native crash catcher, the grouping and the trace decoding), and Sentry with no relay.
2. **Sent automatically, with an off switch** in Settings → Help, and one sentence about it in the release notes, README and website. Not chosen: asking once after the first crash, or only on a tap.
3. **$0 a month.** Sentry Developer and Cloudflare Workers Free. Over a limit, reports are dropped.
4. **Sentry's EU region.** The owner creates the account (the region can't be changed later). The Worker goes in the Cloudflare account that holds `cinemakom.com`; putting it online still needs the owner's yes (C6).

**This changes a promise.** AGENTS.md allows two network calls outside Cinemana, the app says "Nothing leaves the device unless you share it", and the README and website say "No tracking". Reports carry no viewing data and no user ID, but those texts must be corrected in the same release (step C9).

## 3. What we have today (checked in the code)

- `lib/core/diagnostics` writes `current.log` and `previous.log` on the device, and catches Dart errors only.
- `main.dart` starts it after `initMediaKit()`, `initPlatformInfo()`, `initAppDirs()` and `moveDesktopLogs()`. If `initMediaKit()` throws, `runApp` never runs: the app stays on its launch screen and nothing is recorded.
- There is no Kotlin/Java exception handler, no `ApplicationExitInfo`, no native crash capture, and no `Application` class of ours.
- **70% of the Android downloads of 3.1.1 are the 32-bit APK** (815 of 1,166 on 2026-12-24), probably mostly TVs. Many of those run Android versions older than 12, where the system gives no native trace. So we need a crash catcher inside the app, not only Android's records.
- Our Dart code isn't obfuscated. R8's `mapping.txt` and `native-debug-symbols.zip` are built, but the release workflow throws them away. The zip has no symbols for `libmpv.so` or `libmediakitandroidhelper.so`: crashes there would show the library and an address, not function names.

### What Android can tell us

| | Android 7–10 | Android 11 | Android 12 and later |
|---|---|---|---|
| Kotlin/Java exception | our handler: full trace | same | same |
| Native crash | signal handler in the app: trace of the crashed thread | same, plus the reason from the system | same, plus the system's own record (tombstone) with every thread |
| ANR (frozen app) | a watchdog thread | the system's trace | same |
| Low-memory kill | not knowable: looks the same as the user closing the app | reason only, no trace; some devices only say "SIGKILL" | same |
| Killed with no trace | the last startup step | the last step and the reason | same |

`ApplicationExitInfo` never promises a stack for Java exceptions, so our own handler is needed on every version. The system keeps native traces in a buffer shared by all apps, so one can be missing.

**A chance to explain the original crash:** on Android 11+ the system may still hold the record of a crash that happened in 3.1.1. The new version will read those older records on its first start. This works only if the person updates over the old app and the record hasn't been overwritten. Step C3 tests it.

## 4. Where reports go

| | Sentry + our relay | Crashlytics | Only our own endpoint |
|---|---|---|---|
| Dart, Kotlin/Java, ANR | ✅ | ✅ on Android | ✅ we write it |
| Native crashes before Android 12 | ✅ | ✅ with its NDK library | ⚠️ we write a signal handler, the easiest part to get wrong |
| Linux and Windows | ✅ (Breakpad) | ❌ Linux isn't mentioned; Firebase says its Windows support isn't for production | ⚠️ we write both |
| TVs without Google services | ✅ doesn't use them | ✅ "Not Required" in Firebase's docs; TVs aren't mentioned | ✅ |
| Grouping, counts, readable traces | ✅ | ✅ | ❌ we write them |
| Alert on a new crash | ✅ email | ✅ | we write it (Cloudflare can email the owner's verified address) |
| Free limit | 5,000 errors a month, 1 user, 30 days | no charge, 90 days | 100,000 requests a day, 10 ms CPU each |
| Added to the APK | +2.1 MB (arm64), +1.9 MB (32-bit), measured in C1 | not measured | smallest |
| Privacy | our relay removes the IP address and all other fields | goes straight to Google, with an installation ID | nothing leaves our account |
| Spam | the relay stops it | Google's | we write it |
| Upkeep | SDK updates and a small Worker | SDK updates | everything |

**Why a relay and not Sentry directly?** Any app's Sentry key can be read from the APK, and this repo is public. Someone could use up the 5,000 reports in minutes. Sentry's own limit per key needs its Business plan. The relay also:
- applies the list of allowed fields where an app bug can't get around it,
- keeps the user's IP address from Sentry,
- lets us change services later without updating anyone's app.

The app contains only a public address and a meaningless key. The real key is a Worker secret.

**Reached from Iraq?** From this PC, on a network where Cinemana answers, on 2026-12-24: Cloudflare in 0.17 s, Sentry in 0.65–0.76 s, Google's Crashlytics address in 0.46 s, cinemakom.com in 0.59 s. Telegram's API timed out, so alerts don't use it. These were empty requests. C8 sends real reports from Earthlink.

## 5. How it works

### 5.1 The start, in order (Android)
1. **`CinemakomApplication.attachBaseContext`** (new; runs before every plugin and content provider): opens the start record and sets a small Kotlin/Java exception handler.
2. **`Application.onCreate`:** `SentryAndroid.init`, by hand. Reports waiting from last time start leaving here, in the background, before Flutter exists.
3. `MainActivity`, the Flutter engine, the plugins, then Dart's `main()`. Dart gets the record's path as an entry-point argument, so it can write steps before any plugin works.
4. `main()` catches errors from its first line. A failing `initMediaKit()` no longer stops the app on Android, which plays with ExoPlayer.

**Steps** are one line each: `process`, `providers`, `sentry`, `activity`, `engine`, `plugins`, `dart`, `platform`, `dirs`, `run`, `first-frame`, `settings`, `database`, `downloads`, `home`, `healthy`. They're written without forcing the disk, so they survive the app dying (not a power cut) and cost next to nothing.

**A normal start may get at most 50 ms slower**, measured on the phone and the TV. Only after a crash within 2 s of Sentry's own start does Sentry hold the next one, up to 5 s, to send the report. A crash 2–3 s in usually misses that wait, so the report has to leave in the background; in the trial it did, within about half a second.

### 5.2 The recovery screen
- **A bad start** is a crash, native crash, ANR or failed initialization **within 30 s of opening**. Closing the app, or a kill we can't explain, never counts.
- **Two in a row within 24 hours:** the next start shows recovery. 30 s of normal running, or a new app version, resets the count.
- **Native Android, no Flutter:** if the engine or a plugin is what crashes, a Flutter screen would crash too. Plain Android views and two big buttons. The first has focus, so a TV remote works.
- **It says**, in the app's language (else the device's): *Cinemakom closed unexpectedly. Your library and downloads are safe.* Then **Send report**, **Try again**, and *The newest version is at cinemakom.com*. The person may be missing the update that fixes it, and the app's own notice is out of reach.
- **Send report** says Sending, then Sent, or *No connection. It will be sent later.* It works with automatic reports turned off too, because the person asked.
- **Try again** starts normally. If that start fails, recovery comes back straight away.
- It never deletes or resets anything.
- **How it opens:** on Android 9+ an `AppComponentFactory` swaps the activity before Flutter loads, so home-screen icons keep working. Android 7–8 has no such hook. C5 tries a small starter activity there; if that breaks icons or notification taps, those versions get the same screen made in Flutter, which can't help when Flutter itself is the problem.
- **Linux and Windows:** the same screen in Flutter, opened before mpv, the database and Home.

### 5.3 What a report holds
**Only these fields. The relay drops everything else:**
- app version, commit, APK type, phone/TV/desktop
- device maker and model, Android/Linux/Windows version, app language
- total and free memory, free space, low-RAM flag
- seconds since opening, last startup step, reason from the system
- error type, stack trace, loaded libraries (needed to read native traces)
- up to 50 recent events, from fixed words only, such as `player opened`, `phase loading → ready`, `quality 1080`, `network lost`, `HTTP 503`

**The current log must never be sent.** It holds, today:

| In the log | Example of the problem |
|---|---|
| The label under the TV remote's focus | the title being browsed |
| Video IDs from the player and downloads, API paths | what was watched |
| File and folder paths, on desktop with the computer's user name | who it is, and file names |
| Raw error messages | can contain any of these |

So reports use a **separate list of events with fixed words**, never lines copied from `logEvent`. Error *messages* are left out, except for a short list of our own that contain no data. Memory contents and system log lines in Android's native records are left out too.

**No user ID:** Sentry's SDK adds a random installation ID; the app and the relay both remove it. The cost: we count crashes, not people. The daily limit below keeps one device from looking like fifty.

**Limits:** the same crash once a day per device, 5 reports a day per device, 200 KB each, 10 waiting at most, waiting ones deleted after 30 days. The relay adds a limit per address (used in memory, never stored) and a daily total that keeps the month under Sentry's 5,000.

**Can't be sent?** It stays on the device and is tried at the next start and when the network returns. Turning reports off deletes the waiting ones.

**Low-memory kills** are sent only when the app was on screen. In the background they're normal.

### 5.4 Readable traces
Each release keeps `mapping.txt`, the native symbols, and the Linux and Windows symbols. The release workflow uploads them to Sentry with a token from GitHub's secrets, and keeps a copy with the workflow run. **The release fails if they're missing.** For mpv on Android, C7 looks for symbols from its makers.

### 5.5 Alerts
Sentry emails the owner when a **new** crash appears or a fixed one comes back, not for each report.

## 6. Steps

Each step has its own tests and commit. Nothing is pushed or released without the owner.

- [ ] **C0 Decisions** (§2, made 2026-12-24), and the Sentry account (the owner; not made yet).
- [ ] **C1 Trial, thrown away afterwards.** *Passed on emulators 2026-12-24 (§6.1); left: start-up time and playback on a real phone and TV.* Sentry in a test build. Go on only if: native crashes are caught on Android 7, 9, 11 and 14; the app's own filter also applies to native crashes; crash handling doesn't disturb Dart, ExoPlayer or mpv; the size and start-up time fit (**at most +2.5 MB, +50 ms**). *If it fails, we return to decision 1.*
- [ ] **C2 The start record.** `CinemakomApplication`, the steps, the first Java handler, Dart's `main()` guarded from its first line. *Test:* throw at each step; the next start reads the right one.
- [ ] **C3 Catching.** Sentry started natively and joined by Dart; `ApplicationExitInfo`, older records included. *Test:* a crash in an old build, then an update over it: is the record still readable?
- [ ] **C4 Privacy and limits.** The allowed list, fixed-word events, limits, the off switch. *Test:* reports built from data full of fake titles, searches, paths, tokens and IDs contain none of them.
- [ ] **C5 Recovery on Android**, phone and TV, both languages, remote keys, 2× text size.
- [ ] **C6 The relay.** Its code, its tests, and its own copy of the allowed list. Runs on this PC first. **Deployed only after the owner's yes.**
- [ ] **C7 Symbols** in the release workflow, with the check that fails without them.
- [ ] **C8 The proof** (§7), over Earthlink.
- [ ] **C9 Texts.** AGENTS.md, README, the app's strings in both languages, code comments, the release notes; the website in its own repo.
- [ ] **C10 Linux and Windows:** catching, the recovery screen, symbols, the same proof. *This doesn't hold up an Android release.*
- [ ] **C11 A real TV**, last: the 32-bit release APK on the TCL. Every crash in §7, recovery with the remote, start-up time, and `tool/tv_cadence.sh` for smooth 4K. Together with the TV keyboard checks already waiting.

### 6.1 What the trial showed (C1, 2026-12-24)

Sentry 10.10.0 for Flutter (its Android SDK 8.69.1) in a copy of the app: release build, R8, x86-64 emulators, a stand-in server on this PC. The copy and the emulators are in `~/.cache/cinemakom-crash-trial`.

| | Android 7 | 9 | 11 | 14 |
|---|---|---|---|---|
| Kotlin exception | ✅ | ✅ | ✅ | ✅ |
| Native: a signal, a bad pointer in Dart, a crash inside libmpv | ✅ | ✅ | ✅ | ✅ all threads |
| Uncaught Dart error | ✅ | ✅ | ✅ | ✅ |
| ANR | ✅ | ✅ | ✅ | ✅ |
| Crash 2 s after every start, 3 times, no tap | ✅ | ✅ | ✅ | ✅ |

- **Reports leave early:** Kotlin crashes usually before the app is gone, native ones within about 0.5 s of the next start.
- **The app's filter applies to every kind**, native included. No fake title got through.
- **No network:** a Kotlin and a native crash waited on the device and arrived later (Android 11).
- **Readable:** the release's symbols matched by build ID and gave our Dart function names. libmpv gave only its public function name.
- **20,000 handled Java errors** made no false report.
- **Size:** +2.1 MB arm64, +1.9 MB 32-bit (limit 2.5).
- **Start:** +21 ms (780 → 801 ms, median of 15, Android 11 on this PC). Sentry's own start took 35 ms (median) on the main thread; the runs vary by more than the difference, so read it as roughly 20–35 ms. **A TV is much slower, so it may go over the 50 ms limit there.** If so, C3 starts Sentry off the main thread, with our small handler covering the gap.

What the later steps must do because of it:
1. **C4:** clear the installation ID in `contexts.device.id` too, not only the user. On Dart reports it's in the `unknown` map.
2. **C3:** `installErrorCapture` replaces `PlatformDispatcher.onError` without calling the one before it. Uncaught Dart errors would never reach Sentry; it must call it.
3. **C6:** the relay must never answer with an error for a report we want: on any answer of 400 or more the SDK deletes the report. It accepts, and keeps reports itself while Sentry is down.
4. **C6:** the same Kotlin crash can arrive twice, with one `event_id`. The relay drops the second.
5. **C3:** ANRs before Android 11 are seen only while the system shows its "isn't responding" dialog.

Not covered: ARM, a real TV, playback (emulators draw no video), Android 12 and 13, Linux and Windows.

## 7. The proof

A build made with a special flag has a crash menu and can crash by itself at a chosen moment. It uses the **release** build type, with R8, under another package name. `tool/check_no_crash_test.sh` looks inside every published APK and fails the release if any of the test code is there.

| Crash | Must arrive with |
|---|---|
| Dart error | our file and line |
| Kotlin exception | real class names, not R8's short ones |
| Native crash | library and function names |
| ANR | what the main thread was doing |
| **Crash 2 s after every start** | at most 2 crashes, then recovery; the report arrives **without a tap** |
| Crash while plugins load, before Dart | the same, with step `engine` or `plugins` |
| No network, then network | the same report, late, once |
| Low-memory kill on screen (Android 11+) | the reason |

Run on emulators with Android 7, 9, 11, 12 and 14 and on the owner's phone, then on the TV. The owner sees the report that arrived for each. Emulators here are x86, so **only the real TV proves 32-bit ARM**.

## 8. The original crash: guesses

**None of these is confirmed.** They come from reading the start-up code.

1. **A native library that doesn't load.** The plugin list catches `Exception`, but a missing or broken library throws an `Error`, which passes all 18 `catch` blocks. The `jni` plugin loads its library this way, with no protection of its own. It would close the app at the start, on every start.
2. **The phone's graphics driver.** Phones draw with Impeller, mostly on Vulkan, and Home's first posters appear about 2–3 s in. We already turned Impeller off on TVs, for smoothness and not for crashes. This fits the timing best.
3. **Memory.** On a device with 2 GB or less, Home's first images could get the app killed.
4. **The downloads engine**, which starts just after the first screen. Dart errors there are caught; a native or Kotlin one isn't.
5. **Restored data.** Android's automatic backup is on, so a reinstall brings back old settings and download records whose files are gone.

Not a crash, but found on the way: on Android the app loads mpv at every start without using it, and a failure there leaves the launch screen up forever. C2 fixes that.

## 9. Not proved yet

- Real Sentry reports from Earthlink (we only checked that the servers answer), and from mobile networks.
- The start-up cost on a phone and a TV, and that playback isn't disturbed (§6.1).
- Whether Cloudflare's built-in rate limiter works on the free plan: its docs don't say. If not, the relay counts in its database.

## 10. Sources (read 2026-12-24)

[Sentry prices](https://sentry.io/pricing/) · [Sentry limits per key](https://docs.sentry.io/pricing/quotas/manage-event-stream-guide/) · [Sentry ANR](https://docs.sentry.io/platforms/android/configuration/app-not-respond/) · [Sentry tombstones](https://docs.sentry.io/platforms/android/configuration/tombstones/) · [Sentry Flutter on desktop](https://docs.sentry.io/platforms/dart/guides/flutter/troubleshooting/) · [Sentry's early-crash wait](https://raw.githubusercontent.com/getsentry/sentry-java/main/sentry-android-core/src/main/java/io/sentry/android/core/SentryAndroidOptions.java) · [Crashlytics](https://firebase.google.com/docs/crashlytics) · [Firebase without Play services](https://firebase.google.com/docs/android/android-play-services) · [Firebase on Windows](https://firebase.google.com/docs/flutter/setup) · [Firebase privacy](https://firebase.google.com/support/privacy) · [ApplicationExitInfo](https://developer.android.com/reference/android/app/ApplicationExitInfo) · [Workers limits](https://developers.cloudflare.com/workers/platform/limits/) · [Cloudflare email limits](https://developers.cloudflare.com/email-service/platform/limits/) · [Workers rate limiter](https://developers.cloudflare.com/workers/runtime-apis/bindings/rate-limit/)
