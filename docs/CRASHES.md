# Crash reports

**Status (2027-01-01):** built and proved on Android phones, tablets, a TV and Linux; the relay and Sentry are online. **3.2.0 is the first release that sends** (the owner, 2027-01-01): `CRASH_REPORTS` in the release workflow has the relay's address. It came out on 2027-01-01. Left: the website's text (written, not pushed), and Windows (C10).

**What's left**, in order. The steps' details are in §6.

*Before the release that turns reports on:*
- [x] **Push `main`** (the owner, 2027-01-01).
- [ ] **A trial run of the release workflow on GitHub** (the owner's yes; started by hand, it publishes nothing): the symbols of the APKs and the AppImage packed there, and no crash test in them (C7, C10).
- [x] **A real TV** (the owner's TCL, C11): done 2026-12-29 (§6). It also finishes C1. *The TV keyboard's checks (docs/TV.md §7.6), which the same release waits for, are still open.*

*That release (C9, the owner's yes):*
- [ ] `CRASH_REPORTS` in `release.yml` gets the relay's address *(done 2027-01-01)*, and the commit that does it goes through the workflow with the upload to Sentry, which has never run there.
- [ ] The approved texts (§6.8) in the README, the release notes and AGENTS.md *(done 2027-01-01; the notes add "Not on Windows yet")*, and on the website (its own repo): 3.2.0 came out 2027-01-01, the website's text is written and waits for a push.
- [ ] After it's out: look in Sentry for the first real reports, and whether they can be read.

*Later, holding nothing up:*
- [ ] **Windows** (C10): catching, the recovery screen, symbols, the proof. Needs a machine.
- [ ] **Linux on NVIDIA and AMD**: `tool/linux_crash_test.py` with `--symbols` on such a PC (§6.10).
- [ ] **Reports over a mobile network** (§9).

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
- Our Dart code isn't obfuscated. R8's `mapping.txt` and `native-debug-symbols.zip` are built, but the release workflow throws them away.

### What Android can tell us

| | Android 8–10 | Android 11 | Android 12 and later |
|---|---|---|---|
| Kotlin/Java exception | our handler: full trace | same | same |
| Native crash | signal handler in the app: trace of the crashed thread | same, plus the reason from the system | same, plus the system's own record (tombstone) with every thread |
| ANR (frozen app) | a watchdog thread | the system's trace | same |
| Low-memory kill | not knowable: looks the same as the user closing the app | reason only, no trace; some devices only say "SIGKILL" | same |
| Killed with no trace | the last startup step | the last step and the reason | same |

`ApplicationExitInfo` never promises a stack for Java exceptions, so our own handler is needed on every version. The system keeps native traces in a buffer shared by all apps, so one can be missing.

**A chance to explain the original crash:** on Android 11+ the system may still hold the record of a crash that happened in 3.1.1. The new version will read those older records on its first start. This works only if the person updates over the old app and the record hasn't been overwritten. It works (§6.3).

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
1. **`CinemakomApplication.attachBaseContext`** (runs before every plugin and content provider): opens the start record and sets a small Kotlin/Java exception handler.
2. **`Application.onCreate`:** `SentryAndroid.init`, by hand (`CrashReports.kt`), then the system's records of the last exits are read on a thread. Reports waiting from last time start leaving here, in the background, before Flutter exists.
3. `MainActivity`, the Flutter engine, the plugins, then Dart's `main()`. Dart gets the record's path as an entry-point argument, so it can write steps before any plugin works.
4. `main()` catches errors from its first line. A part that fails is recorded and the start goes on without it (`_attempt`); if `main()` itself fails, the record says so. Android no longer runs `initMediaKit()`: it plays with ExoPlayer.

**Steps** are one line each: `process`, `providers`, `sentry`, `ready`, `activity`, `engine`, `plugins`, `dart`, `platform`, `dirs`, `settings`, `run`, `first-frame`, `database`, `downloads`, `home`, `healthy` (30 s after the first frame). A step is written when it **begins**, so the last one is what was running when the app died. After `run` the order varies: some devices draw the first frame before the database opens. They're written without forcing the disk, so they survive the app dying (not a power cut) and cost next to nothing. When Home shows content and its first picture is only noted for the start's times in the activity log (`start`), never as a step (docs/OPTIMIZATION.md Z1).

**The record** (`StartRecord.kt`, `start_record.dart`) is one small file per start, in `no_backup/starts`, the last 6 kept:
- **Not backed up:** restored on a new phone, it would look like that phone's crash.
- **Numbered, not dated:** a TV's clock can start in 1970.
- **`ready`** means the process is up. A start that ends there was a download's work with nobody looking, and is dropped, so it can't hide the start before it. A native crash exactly there looks the same; C3's system record tells them apart on Android 11+.
- **A Java exception** is written with its cause's class and its trace, never its message.
- **Read at the next start,** and shown in the activity log: `last start: 3.1.1+5011, last step plugins, crash java.lang.UnsatisfiedLinkError main`.

**One way out** (C3): only Sentry's Android SDK is in the app, not its Flutter package, which adds screen recording on Android and a native library on Linux and Windows. Dart hands its errors to Kotlin (`crash_reports.dart`), so every kind of report passes the same `prepare` in `CrashReports.kt`. Who catches what:

| | Caught by |
|---|---|
| Kotlin/Java, native, ANR after `sentry` | Sentry |
| A crash before `sentry` | the start record, sent by the next start |
| Uncaught Dart errors, a part of the start that failed, a failed `main()` | our handlers in `diagnostics.dart` and `main.dart`; before the plugins, the start record |
| Low-memory and unexplained kills on screen, crashes of 3.1.1 and older | the system's records (`CrashEvents.exit`, Android 11+), and Sentry's reading of its native traces (12+) |

**Off without an address:** a build catches and sends only if made with `--dart-define=CRASH_REPORTS=…`. No release has one yet (§6.6).

**A normal start may get at most 50 ms slower**, measured on the phone and the TV. Only after a crash within 2 s of Sentry's own start does Sentry hold the next one, up to 5 s, to send the report. A crash 2–3 s in usually misses that wait, so the report has to leave in the background; in the trial it did, within about half a second.

### 5.2 The recovery screen
- **A bad start** is a crash, native crash, ANR or failed initialization **within 30 s of opening**. Closing the app, or a kill we can't explain, never counts.
- **Two in a row within 24 hours:** the next start shows recovery. 30 s of normal running, or a new app version, resets the count.
- **Native Android, no Flutter:** if the engine or a plugin is what crashes, a Flutter screen would crash too. Plain Android views and two big buttons. The first has focus, so a TV remote works.
- **It says**, in the app's language (else the device's): *Cinemakom closed unexpectedly. Your library and downloads are safe.* Then **Send report**, **Try again**, and *The newest version is at cinemakom.com*. The person may be missing the update that fixes it, and the app's own notice is out of reach.
- **Send report** says Sending, then Sent, or *No connection. It will be sent later.* It works with automatic reports turned off too, because the person asked.
- **Try again** starts normally. If that start fails, recovery comes back straight away.
- It never deletes or resets anything.
- **How it opens** (C5, `Recovery.kt`, `RecoveryScreen.kt`): in the same activity, on every Android version. Flutter asks `MainActivity` for its engine after Android's own part of `onCreate` and before it loads any native code; `MainActivity` refuses, and shows the plain views. Icons and notification taps aren't touched, so the plan's `AppComponentFactory` and starter activity weren't needed. It relies on `FlutterActivity` ignoring every later call while it isn't attached: after a Flutter upgrade run `tool/recovery_test.py`.
- **What counts is read from the start records**, and from the system for what the app can't write down itself: `ApplicationExitInfo` on Android 11+ (native crash, ANR), Sentry's crash marker on 8–10. So on Android 8–10 a **native** crash counts only when reports are on, and an ANR never does.
- **Without an address** (every release so far) the screen has only Try again.
- **Send report** with reports on sends what waits. With reports off it sends that one crash, past the daily limit, then everything goes back to off.
- **Linux** (Windows later): the same screen in Flutter, drawn without the graphics card and with no plugins, before mpv, the database and Home (§6.10).

### 5.3 What a report holds
**Only these fields. The relay drops everything else:**
- app version, commit, APK type, phone/TV/desktop
- device maker and model, Android/Linux/Windows version, app language; on Linux also the desktop (GNOME) and the graphics driver (i915)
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

**How it's done** (C4): `ReportFilter.kt` makes a new report of the allowed fields; anything else, also what a later Sentry adds, isn't copied. The events are `CrashReports.note(ReportNote…)`, an enum's name and a number at most, kept in the start record so they outlive any crash. `relay/worker.js` has the same list again, and tests compare the words of all three places. Requests that fail because Cinemana can't be reached aren't reported: away from its network that's every request.

**Turned off, then on:** what happened while off is never sent, though Android remembers it. What Android remembers of earlier crashes is noted in `no_backup/crash-reports-sent`, not only in Sentry's cache: Android empties caches on a full device, and the old crashes would be sent again.

**Can't be sent?** It stays on the device and is tried at the next start and when the network returns. Turning reports off deletes the waiting ones.

**Low-memory kills** are sent only when the app was on screen. In the background they're normal.

### 5.4 Readable traces
Each release keeps `mapping.txt`, the native symbols, and the Linux and Windows symbols. The release workflow uploads them to Sentry with a token from GitHub's secrets, and keeps a copy with the workflow run. **The release fails if they're missing.**

### 5.5 Alerts
Sentry emails the owner when a **new** crash appears or a fixed one comes back, not for each report.

## 6. Steps

Each step has its own tests and commit. Nothing is pushed or released without the owner.

- [x] **C0 Decisions** (§2, made 2026-12-24), and the Sentry account (the owner, 2026-12-28; EU region, §6.9).
- [x] **C1 Trial, thrown away afterwards.** *Passed on emulators 2026-12-24 and on an ARM tablet 2026-12-27 (§6.1), and on a real TV 2026-12-29 (C11).* Sentry in a test build. Go on only if: native crashes are caught on Android 7, 9, 11 and 14; the app's own filter also applies to native crashes; crash handling doesn't disturb Dart, ExoPlayer or mpv; the size and start-up time fit (**at most +2.5 MB, +50 ms**). *If it fails, we return to decision 1.*
- [x] **C2 The start record** (2026-12-27, §6.2). `CinemakomApplication`, the steps, the first Java handler, Dart's `main()` guarded from its first line. *Test:* throw at each step; the next start reads the right one.
- [x] **C3 Catching** (2026-12-27, §6.3). Sentry started natively, Dart's errors handed to it; `ApplicationExitInfo`, older records included. *Test:* a crash in an old build, then an update over it: is the record still readable?
- [x] **C4 Privacy and limits** (2026-12-27, §6.4). The allowed list, fixed-word events, limits, the off switch. *Test:* reports built from data full of fake titles, searches, paths, tokens and IDs contain none of them.
- [x] **C5 Recovery on Android** (2026-12-27, §6.5; a real TV's remote in C11), phone and TV, both languages, remote keys, 2× text size.
- [x] **C6 The relay.** *Online at `reports.cinemakom.com` since 2026-12-28, with the owner's yes (§6.6).* Its code, its tests, and its own copy of the allowed list. Runs on this PC first. **Deployed only after the owner's yes.**
- [ ] **C7 Symbols** in the release workflow, with the check that fails without them. *Android's written and tested on this PC 2026-12-28 (§6.7); and with the real Sentry (§6.9), its token in GitHub's secrets since the same day; left: one run there. Linux's since the same day (§6.10); Windows with C10.*
- [x] **C8 The proof** (§7), over Earthlink. *2026-12-28: the phone and tablet pass every check with the relay on this PC (§7.1), and the tablet's crashes went through the one online (§7.2). Mobile networks: §9.*
- [ ] **C9 Texts** (approved, in §6.8; they go out with the release that turns reports on). AGENTS.md, README, the app's strings in both languages, code comments, the release notes; the website in its own repo.
- [ ] **C10 Linux and Windows** (Linux ✅, Windows open): catching, the recovery screen, symbols, the same proof. *Linux is done (2026-12-28, §6.10), but for one run of the release workflow; Windows waits for a machine. This doesn't hold up an Android release.*
- [x] **C11 A real TV** *(2026-12-29, the TCL, Android 14, 32-bit)*. Every crash in §7 is reported, and the recovery screen passes every step with a remote (`crash_reports_test.py`, `recovery_test.py`: they press a TV's keys now; the freeze and Back were run again by themselves once the tools were right). **Start:** a release with reports on takes about 15 ms longer until the app is built (380 and 397 → 396 and 412 ms, 14 starts of each, in turns); until Home shows content the runs differ by more than that. **4K** is smooth once the TV draws with Skia (docs/TV.md §9). *The TV keyboard's checks are still open.*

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

**On a real tablet (2026-12-27):** the same two builds, with and without Sentry, on an HONOR HEY3-W00 (Android 16, 64-bit ARM).
- **Start:** +16 ms (352 → 368 ms, median of 14 each, taken in turns).
- **Playback:** the same film in both, 2 × 6 s each at 60 Hz: 2 late frames with Sentry, 2 without.

Not covered: Android 12 and 13, Linux and Windows.

### 6.2 What the start record showed (C2, 2026-12-27)

`tool/start_record_test.py` ended a release build (`CRASH_TEST`) at each of the 15 steps, by a native signal and by an exception, and checked what the next start read.

| Android 7 | 9 | 11 | 14 | 16 (the tablet, ARM) |
|---|---|---|---|---|
| ✅ | ✅ | ✅ | ✅ | ✅ from the log only: no root |

- Also right on a phone with Android 15, with the 32-bit APK (after mpv was taken out, §8).
- Every step was read back right, with the exception's real class. No message got into a record.
- An error in `platform` or `dirs` is recorded and the app still starts.
- An error that ends `main()` is recorded, but the launch screen stays up until C5's recovery screen.
- **Up to Android 8,** a crashed app stays until someone closes "has stopped". The record is written before that.

### 6.3 What catching showed (C3, 2026-12-27)

`tool/crash_reports_test.py` ends a release build (`CRASH_TEST`) in every way and checks the report that reaches a stand-in for the relay on this PC.

| | Android 7 | 9 | 11 | 14 | 15 (phone, 32-bit) | 16 (tablet) |
|---|---|---|---|---|---|---|
| Kotlin, before Sentry's start and after | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Dart: before the plugins, in `main()`, in a widget | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Native signal | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| ANR | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |
| Killed on screen | – | – | ✅ | ✅ | needs root | needs root |
| No network, then network: both, once | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |

The phone and tablet ran the build before two small fixes, to a trace and to the order of nested exceptions (§7.1).

- **An old version's crash can be reported.** The published 3.1.1 crashed natively and in Java, then the new version was installed over it. On its first start it sent both, once: on Android 14 the native crash with its full trace (297 frames), on Android 11 the reason only. A Java crash of 3.1.1 has only its reason. They carry no version: the system doesn't record one.
- **Start:** no difference on the phone (305 → 293 ms, 14 starts each), +15 ms on the tablet (360 → 375 ms). Sentry's own part is 8 ms and 15 ms of that.
- **Size:** +1.2 MB (64-bit), +0.9 MB (32-bit). The trial's 2 MB had Sentry's Flutter package in it.
- **ANRs from Android 11** are reported only when the app was closed because of one (the person pressed Close). If it recovers, or is force-stopped, there's nothing to report.
- **Before Android 11** the system declares an ANR only when a second key or tap waits behind the first.
- **The same Java crash can arrive twice** with one `event_id` (seen on the tablet and Android 9), as in the trial.
- **Kotlin names are R8's** (`a0`, file `r8-map-id-…`) until C7 uploads the symbols. Dart's are readable already.
- **C4 must take out** what Sentry adds by itself: time zone, boot time, battery, screen size, permissions, activity names, memory registers, and library paths, which hold a random name made at each install.

### 6.4 What privacy and limits showed (C4, 2026-12-27)

- **Every field filled with fake private text** (a title, a search, a path with a name, a signed link): none of it is in the report, in the app (`ReportFilterTest.kt`) or the relay (`worker.test.js`). In the real app on emulators the reports held only the allowed fields.
- **Size:** 42–144 KB of JSON before zipping, the largest a native crash with every thread. Over 200 KB the other threads go first.
- **The switch**, pressed in the real Settings: a waiting report was deleted, crashes while off weren't sent, nor were they after turning it on; the next one was.
- **The same crash twice** in a day arrived once.

### 6.5 What the recovery screen showed (C5, 2026-12-27)

`tool/recovery_test.py`, release builds on emulators:

| | Android 7 | 9 | 11 | 14 |
|---|---|---|---|---|
| Two Kotlin crashes before Dart, then recovery; both reports left without a tap | ✅ | ✅ | ✅ | ✅ |
| Two native crashes; `main()` failing twice | ✅ | ✅ | ✅ | ✅ |
| An ANR, then a native crash | – | – | ✅ | ✅ |
| Killed twice, nobody knows why: no recovery | ✅ | ✅ | ✅ | ✅ |
| Back, and it's there next time; Try again while broken comes straight back; Try again once it works opens Home | ✅ | ✅ | ✅ | ✅ |
| 30 s of running well begins the count anew | ✅ | ✅ | ✅ | ✅ |
| Reports off: Send report sends that one crash, and says so without a network | ✅ | ✅ | ✅ | ✅ |
| Arabic, 2× text, sideways, with arrow keys | ✅ | ✅ | ✅ | ✅ |

- **Found and fixed:** after a touch, with the buttons below a small screen, Android 9 sent the remote's keys nowhere.
- Before Android 9 the system's own "keeps stopping" notice can lie over the screen; it closes with a tap.

**On Android 8.0 (2026-12-28),** the oldest version since Android 7 was dropped, on a rooted emulator with `minSdk 26`: the start record (94 checks), the reports (14) and the recovery screen (12) all passed.

### 6.6 The relay (C6, online 2026-12-28)

`relay/worker.js` is one file without dependencies. `node --test relay/` has 15 tests, and `tool/crash_reports_test.py --relay` sent every kind of crash from the emulators through it: all arrived intact, and a Java crash sent twice arrived once.

- **It answers 200 before Sentry has the report**, then tries three times over 10 s. The app's SDK deletes a report on any HTTP error and keeps it only when the connection fails. If Sentry is down for longer, that report is lost.
- **Limits:** 60 an address in ten minutes (many homes can share one behind a provider; in memory only), 40 of one kind a day, 150 a day in all, 300 KB zipped and 1 MB unzipped.
- **What it stores:** a day's counts and report IDs, deleted after two days. No addresses, no logs.
- **Online:** the Worker `cinemakom-reports` at `reports.cinemakom.com`, its D1 database kept in the EU, Sentry's address as the secret `SENTRY_DSN`. The app's address is `https://<PUBLIC_KEY in relay/wrangler.toml>@reports.cinemakom.com/1`. No release has it yet: that's `CRASH_REPORTS` in the release workflow, together with C7 and C9.
- **Proved there:** a wrong path, key or body and a too big one are refused, a report sent twice arrives once, one address is held after 60 (sent with junk). 18 reports, 6 of them from the app on an Android 14 emulator (every kind of crash), were all in Sentry, readable and without a city.
- **CPU:** Cloudflare's free plan gives a request 10 ms. A phone's native crash lists all 450 loaded libraries and took up to 14 ms. The relay keeps only those a trace points into (about 14): the largest we have (193 KB, the tablet's) take 9 ms on a cold start and 4–7 ms after. Measure again after a change that makes reports bigger: `npx wrangler tail cinemakom-reports --format json` has `cpuTime`.
- **To publish a change** (the owner's yes): `node --test relay/`, then `npx wrangler deploy` in `relay/`.

### 6.7 Readable traces so far (C7, 2026-12-28)

- **Kotlin:** a report couldn't say which `mapping.txt` it needs. Now `CrashEvents.nameMapping` puts an ID in it, made from the version that crashed, and the release's mapping is uploaded under the same ID. An old version's crash, reported after an update, gets the old version's. Sentry's Gradle plugin would do it with a random ID and more in the build; it isn't needed.
- **Native and Dart** match by build ID by themselves. `libsqlite3.so`, `libcnativeapi.so` and `libdatastore_shared_counter.so` have none, so a crash inside those shows only who called it. Sentry's own two libraries come without symbols.
- **`tool/crash_symbols.py pack`** runs in the release workflow after the build and fails unless the mapping and symbols are exactly those APKs'. The zip (39 MB) stays with the workflow run for 90 days, the most GitHub allows.
- **`tool/crash_symbols.py upload`** runs only once `CRASH_REPORTS` at the top of `release.yml` has the relay's address, and fails the release without the secret `SENTRY_AUTH_TOKEN` and the variables `SENTRY_ORG` and `SENTRY_PROJECT`. It uses one fixed sentry-cli, checked by SHA-256, whose `--uuid` is hidden in its help: check it at an update.
- **Tested:** the tablet's real reports read with a packed zip: `ao.a0:81` became `CrashTest.at (CrashTest.kt:31)`, and all 34 native addresses in Flutter's and our library got a function name. Another build's APK was refused. The upload ran against a stand-in on this PC.
- **On GitHub:** the secret `SENTRY_AUTH_TOKEN` (an organization token named for GitHub's releases, tried with a real upload before it was saved) and the variables `SENTRY_ORG` and `SENTRY_PROJECT`. If it leaks, delete it in Sentry (Settings → Organization Tokens) and save a new one.
- **Not tested:** the workflow on GitHub.

### 6.8 The texts (C9, the owner approved them 2026-12-28)

They go out in the release that turns reports on, not before. Already changed, as it's true either way: the Activity log's note says *this log* never leaves the device.

**README, "No tracking"**, added at its end:
> If the app crashes, it sends its developer a report: where it stopped, and on what device and version. Never what you watch, search for or download, and nothing that identifies you. You can turn that off in Settings → Help too.

**Release notes:**
> **Crash reports.** If Cinemakom crashes, it now tells me where it stopped, and on what device and version, so I can fix it. It never sends what you watch, search for or download, or anything that identifies you. To turn it off: **Settings → Help → Send crash reports**.

> **تقارير الأعطال.** إذا تعطّل سينماكم، يخبرني الآن أين توقف وعلى أي جهاز وإصدار، لأتمكن من إصلاحه. لا يرسل أبداً ما تشاهده أو تبحث عنه أو تنزّله، ولا أي شيء يدل عليك. لإيقافه: **الإعدادات ← المساعدة ← إرسال تقارير الأعطال**.

**The website** (its own repo): the same sentence wherever it says "No tracking".

**AGENTS.md:** "makes two calls and no others" becomes three, with the relay's address and what a report may hold; and `docs/CRASHES.md`'s line there.

### 6.9 The real Sentry (2026-12-28)

The organization is in the EU region (`de.sentry.io`), with one project, `cinemakom`. Set in it: IP addresses are never stored, and a stack trace rule so that our Kotlin isn't shown as a library's (`stack.module:io.github.sharon_xa.** +app`). `tool/crash_symbols.py upload` ran against it, and an Android 14 emulator's crashes went there through the relay on this PC.

**All four kinds arrived and can be read:** Kotlin with file and line, Dart with file and line, a native crash and a freeze down to our Dart functions. Three things only the real one could show, all fixed:

- **It added the city.** Sentry looks up the address a report comes from, also with IP storage off and nothing in the report. The relay puts `0.0.0.0` in each: no city since. On Cloudflare it would have been that of the server near the person.
- **Wrapped exceptions were named after the wrapper** (`RuntimeException`). With `exception_id` and `parent_id` Sentry takes the outermost, so neither the app nor the relay sends them; it takes the last, the cause.
- **A freeze had no names.** Android writes `base.apk (offset 0x5c000)`, which our filter took for a private path, and the relay dropped the frame's `rel:<debug ID>`. The device test now fails on a native frame without its library.

**Reading a trace:** Dart keeps one copy of functions with the same code, so a name can be its twin's: a crash in the phone's Home says `_TvHomeScreenState.initState`. Trust the tag `ui`.

**Sentry's CLI keeps answers for a while:** ask for another URL (`&per_page=5`) to see new events.

### 6.10 Linux (C10, 2026-12-28)

**Who does what.** The runner (C++) opens the start record, catches native crashes and freezes from before GTK is up, and only writes files. Dart makes the reports and sends them, at the next start (its own errors at once).

- **Sentry's library** is `third_party/sentry_native` (0.17.8, the version Android's SDK has), built into the app's own program with its `inproc` catcher: no second program, no memory copied, and no network of its own. What it writes has a random ID and full paths, so nothing of it is sent as it is: `DesktopReports` makes a new report of the allowed fields, as `ReportFilter.kt` does.
- **A freeze** is 8 s without an answer from the main thread, where GTK and Dart both run. After that it looks again for 3 s: an app stopped by Ctrl+Z or a frozen session looked frozen as it went on. Sleep doesn't count. Off in debug builds: a breakpoint is a freeze.
- **The recovery screen** is Flutter: a second toolkit only for this would be more to break. It's drawn without the graphics card, and no plugin is registered, since those may be what crashes. Flutter's software drawing needs Impeller off too, or its first text ends the app. **After a Flutter upgrade run `tool/linux_crash_test.py`.** If the engine itself can't start, this screen can't either: then the crash is only reported by a later start that works.
- **Try again** starts the program anew, in the same process ID.
- **`main` failing ends the app** (exit code 1). It used to stay without a window, and since only one runs at a time, opening it again did nothing.
- **Files**, in the state folder: `starts/`, `crashes/` (`waiting/` is what Dart made), and the marks `crash-reports-off`, `crash-reports-sent` and `app-language`.
- **Not caught:** a kill, also by the system when memory runs out. The start record has the last step, but a kill looks like the person closing the app, so it's neither reported nor a bad start.
- **Two more tags**, as most Linux trouble depends on them: `desktop` and `gpu` (the driver's name). The relay online lets them through since the same day (the owner's yes).

**Readable traces.** `tool/build_appimage.sh --symbols <folder>` packs the function names of exactly the libraries in the AppImage, matched by build ID, and fails when one is missing: our program, the Dart code (`--save-debugging-info`), the plugins, mpv, FFmpeg (now built with `--disable-stripping`; the copy that ships is stripped) and the rest. The release workflow does that and uploads it as for Android. **Flutter publishes no symbols of its Linux engine**, so its functions stay addresses; `libcnativeapi.so` too.

**`tool/linux_crash_test.py`** runs the real app on invisible screens with folders of its own, and its reports go through the relay's code on this PC. `--symbols` adds crashes inside mpv and FFmpeg: while a video plays, it overwrites the start of one function in the app's memory, and checks that the report names that function. `--desktop` runs it all in GNOME 46 (Ubuntu 24.04), KDE's KWin 6.8 (Fedora) or Hyprland 0.57 (Arch), each in a container.

**Proved:** every part of it passes on the AppImage. With `--live` its nine crashes went through the relay online: all nine were in Sentry, without a city or a private path, our C++, plugin and Dart functions by name, Dart's with file and line. The system's own libraries (GTK, libc) differ on every distribution and stay addresses. Start-up, 24 starts each, taking turns: 332 ms to the window with it, 331 without. The AppImage grew by 0.3 MB since December 13.

**On the four desktops** (sway, GNOME, KDE, Hyprland) all 34 checks pass, the recovery screen by keyboard and a 4K video included.

**Crashes inside FFmpeg (decoding, reading the file) and mpv (its core, drawing)** arrive with the whole trace, down to the start of their thread, and Sentry names each after the function that broke. The system may write its own dump of the app first, which takes seconds on a busy PC: opening the app again meanwhile does nothing, as with any program that opens only once.

**Found on the way:** on a computer without a system bus (WSL, a container) every start had an error nobody caught, which would have been a report a day from each (patch AM in `third_party/README.md`).

**Not proved:** an AMD or NVIDIA graphics card (this PC's is Intel), and a whole GNOME or KDE session, with its panels and settings.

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

Run on emulators with Android 8, 9, 11, 12 and 14 (Android 7 was dropped on 2026-12-28) and on the owner's phone, then on the TV. The owner sees the report that arrived for each. Emulators here are x86, so **only the real TV proves 32-bit ARM**.

### 7.1 On the owner's phone and tablet (2026-12-28)

"Cinemakom Crash Test" over wireless debugging, removed afterwards. The phone ran the 32-bit APK, the one most people have.

| | Phone (CPH2423, Android 15, 32-bit APK) | Tablet (HONOR HEY3-W00, Android 16, 64-bit) |
|---|---|---|
| `tool/crash_reports_test.py --relay` | 14 of 14 | 14 of 14 |
| `tool/recovery_test.py` | 10 of 10 | 10 of 10 |
| Its reports read with that build's symbols (§6.7) | ✅ | ✅ |
| Start, median of 14, with reports and without | 314 and 354 ms | 395 and 396 ms |
| Sentry's own part of it | 10 ms | 13 ms |

- [x] **The owner looked at the recovery screen**, in English and Arabic: the words are right (2026-12-28; `build/recovery/`).

What needs root was tried only on emulators: killed twice, Send report with reports off, Arabic at 2× text.

- **A crash in Home was reported as `first-frame`** on the phone: it's so fast that Home begins before the first frame is on screen, which is only told afterwards. `Start.lastStep` now skips it when a later part had begun. The recovery run on the phone and everything on the tablet were with the build before this.
- **HONOR stops an app that has crashed many times**, once, as it's opened again (`iAware`, `CrashClean`): it closes before any of our code runs, and the next press opens it. The start record doesn't see it, so it counts neither as a good start nor a bad one. The tests press again.
- **To compare start-up times**, build both APKs with `--split-per-abi`. Without it a 32-bit build also holds 64-bit libraries, the phone runs it as 64-bit without Flutter, and what's timed is the recovery screen.

### 7.2 Through the relay online (2026-12-28)

The tablet, on the owner's home network, where Cinemana answers: a release build with the relay's real address crashed seven ways (Kotlin in `process` and `plugins`, Dart in `dart`, `run` and Home, a native crash and a freeze in Home). **All arrived in Sentry**, 9 of 9 with two repeats, with no city or address, and read down to our file and line, or our function for the native crash and the freeze. An Android 14 emulator's did the same (§6.6).

- **Upload the symbols before the first crash:** Sentry reads a Kotlin trace as it arrives and doesn't come back to it. The first two came before the mapping had, and stayed unreadable. The release workflow publishes only after the upload.
- A report can take 10–20 s to be listed.

## 8. The original crash: guesses

**None of these is confirmed.** They come from reading the start-up code.

1. **A native library that doesn't load.** The plugin list catches `Exception`, but a missing or broken library throws an `Error`, which passes all 18 `catch` blocks. The `jni` plugin loads its library this way, with no protection of its own. It would close the app at the start, on every start.
2. **The phone's graphics driver.** Phones draw with Impeller, mostly on Vulkan, and Home's first posters appear about 2–3 s in. We already turned Impeller off on TVs, for smoothness and not for crashes. This fits the timing best.
3. **Memory.** On a device with 2 GB or less, Home's first images could get the app killed.
4. **The downloads engine**, which starts just after the first screen. Dart errors there are caught; a native or Kotlin one isn't.
5. **Restored data.** Android's automatic backup is on, so a reinstall brings back old settings and download records whose files are gone.

Not a crash, but found on the way: on Android the app loaded mpv at every start without using it, and a failure there left the launch screen up forever. **Out since 2026-12-27 (the owner):** Dart no longer starts it (C2), and the APK no longer has it, so its plugin can't load it before Dart either. The APKs went from 41.4 to 28.6 MB (64-bit) and from 38.4 to 26.4 MB (32-bit). A film's frames were as even as before on a tablet (64-bit, Android 16) and a phone (the 32-bit APK, Android 15).

## 9. Not proved yet

- Reports from mobile networks (from the owner's home network they arrive, §7.2).
- The start-up cost on a TV, and that playback isn't disturbed there (§6.1: both fine on a tablet).

## 10. Sources (read 2026-12-24)

[Sentry prices](https://sentry.io/pricing/) · [Sentry limits per key](https://docs.sentry.io/pricing/quotas/manage-event-stream-guide/) · [Sentry ANR](https://docs.sentry.io/platforms/android/configuration/app-not-respond/) · [Sentry tombstones](https://docs.sentry.io/platforms/android/configuration/tombstones/) · [Sentry Flutter on desktop](https://docs.sentry.io/platforms/dart/guides/flutter/troubleshooting/) · [Sentry's early-crash wait](https://raw.githubusercontent.com/getsentry/sentry-java/main/sentry-android-core/src/main/java/io/sentry/android/core/SentryAndroidOptions.java) · [Crashlytics](https://firebase.google.com/docs/crashlytics) · [Firebase without Play services](https://firebase.google.com/docs/android/android-play-services) · [Firebase on Windows](https://firebase.google.com/docs/flutter/setup) · [Firebase privacy](https://firebase.google.com/support/privacy) · [ApplicationExitInfo](https://developer.android.com/reference/android/app/ApplicationExitInfo) · [Workers limits](https://developers.cloudflare.com/workers/platform/limits/) · [Cloudflare email limits](https://developers.cloudflare.com/email-service/platform/limits/) · [Workers rate limiter](https://developers.cloudflare.com/workers/runtime-apis/bindings/rate-limit/)
