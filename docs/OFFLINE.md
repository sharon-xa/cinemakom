# Offline, and the wrong network: plan

*(2026-12-13. N1–N6 are built: the app knows Cinemana can't be reached, says why, shows the Offline Home on phones, tablets, desktop and the TV, plays what's downloaded from every page, loads by itself when it's back, and its downloads wait and go on. Left: N7's proof on Windows, then the owner's sign-off (the phone, the TV and Linux are done). Read this before touching what the app does when Cinemana can't be reached.)*

**Goal:** opening Cinemakom without Cinemana is a normal way to use it. Within 5 seconds the app says what's wrong in one sentence, puts what still works (the downloads) in front, and goes back to normal by itself when Cinemana is back. On Android phones and tablets, Android TV, Linux and Windows.

## 1. The two cases

Cinemana only answers on Earthlink. So there are two ways to be without it, and the second is the common one: leaving the house is enough.

| | **No network** | **Wrong network** |
|---|---|---|
| When | Wi-Fi off, airplane mode, cable out | Mobile data, another ISP, probably a VPN; also Earthlink's own line down behind a working Wi-Fi |
| The system says | no network | connected, "with internet" |
| A request | fails at once | **gets no answer at all** |

### 1.1 What happened before N1 *(measured 2026-12-13, the phone, release 2.0.0)*

| | No network (Wi-Fi off) | Wrong network (mobile data) |
|---|---|---|
| Cinemana's servers | unreachable | Names resolve (46.151.64.x), then silence: 100% of pings lost to all 5 hosts tried, connections time out. Not refused, no error page |
| Home opens | errors within 1 s | **empty boxes for over 45 s**, errors by 70 s (`ApiClient`: 30 s to connect, tried twice) |
| What it says | "No connection. Check your internet and try again." | **"Cinemana is taking too long to answer."** Wrong: it will never answer here |
| How often | once per row, each with its own Try again | the same |
| The status page | unreachable | reachable (it isn't Shabakaty's host), and says all is well |

- **Downloads aren't mentioned on Home** in either case. They're only in their tab, the fourth.
- **Nothing recovers by itself.** 10 s after the Wi-Fi was back, Home still showed every error.
- Continue watching offers Play on a title that can't play. Details shows the same error twice.
- Not measured: the TV, Linux and Windows. They share the API client, so the same waits are expected. Only one mobile carrier was tried, and no VPN.

### 1.2 Found in the code *(read, not yet seen happening)*

1. **A download doesn't notice coming home.** Android tells the app only "network" or "no network" (`ConnectivityStreamHandler`), and Wi-Fi → mobile data → Wi-Fi is "network" all along. A download that failed on mobile data waits for its slow retry, up to 30 min, and after 12 of them for the app to be opened.
2. **Up next can skip an episode.** Offline, the player's list is only the downloaded episodes, so with 4 and 6 downloaded, 6 starts by itself after 4.
3. **A finished episode's card disappears** from Continue watching offline, even when the next episode is downloaded: its series' list can't load.
4. **A downloaded series' page can't play its episodes** offline: Details only knows the server's list. Only Downloads can.
5. **Posters of downloads can vanish.** They live in the general image cache, which drops a file unused for 30 days, and Android may clear it.
6. **The genres stay on the built-in list** for the whole session after an offline start, and the Library's refresh isn't tried again.
7. **A downloaded video waits up to 3 s** on the wrong network before it starts, for details that can't come (`offlineWait`). *Fixed in N5.*

## 2. Decisions

| # | Decision | By |
|---|---|---|
| 1 | When Cinemana can't be reached, the app opens on an **Offline Home**: one message with Try again, the downloads, then Continue watching. Not the Downloads tab, not a saved copy of the last Home | owner, 2026-12-13 |
| 2 | Android phones and tablets, the TV, Linux and Windows all get it | owner, 2026-12-13 |
| 3 | The app decides by **trying Cinemana itself**, never by the kind of network, the ISP's name or the Wi-Fi's name. No `whatismyip` (AGENTS.md), no location permission | owner, with the plan |
| 4 | Content already on screen is never taken away when the connection goes | owner, with the plan |

## 3. Rules

- **O1 Only Cinemana's own answer counts.** The system's "connected" says when to look and which message fits, never whether Cinemana works. Any HTTP answer from it, even an error, means reachable.
- **O2 Five seconds at most** from opening the app, or a tap, to either content or the reason.
- **O3 One problem, one message.** Never the same error in every row.
- **O4 What's downloaded always works:** found from Home, its own page and Continue watching, and it starts without waiting for the network.
- **O5 It comes back by itself.** Try again stays, for people who don't want to wait.
- **O6 A wrong "unreachable" heals in seconds.** Checks go on while it's shown, and any answer ends it.
- **O7 Downloads are never paused because of it.** It only adds "Cinemana is back" to what makes them continue, and changes a failure into a wait. `docs/DOWNLOADS.md` §4 stays the contract.
- **O8 TV: focus is never moved or lost by the network** changing (`docs/TV.md` R7, R11).

## 4. Design

### 4.1 `Reachability` (`lib/core/network/reachability.dart`)

One notifier both UIs watch: `unknown` (treated as reachable), `reachable`, `noNetwork`, `unreachable`.

**The check:** a `HEAD` to `https://cinemana.shabakaty.com/`, 4 s at most. Any HTTP status counts. On Earthlink it takes about 0.1 s. HTTPS, so a hotel's login page can't pass for Cinemana, and a real request, so it goes through the system's proxy as the API's do. A check that fails at once with the network up is tried again every 0.5 s within its 4 s: just after a Wi-Fi joins, names don't resolve yet. Nothing is sent to anyone else.

**When it runs:**
- at launch, beside the first requests;
- when a request fails with `network` or `timeout`, or a download gets no answer (N6);
- when the system's network changes, the app comes to the front, or Try again / F5;
- while it can't be reached and the app is in front: after 5, 10, 20, 40, then every 60 s. Never in the background.

**A request's answer counts too:** any HTTP answer from the API says `reachable`, even during a failing check. A failed request only starts a check.

**When it fails,** the system's answer picks the state: no network → `noNetwork`, otherwise `unreachable`.

### 4.2 The API client

- New `ApiErrorKind.offline` and `unreachable`. While Cinemana can't be reached, requests from the screens fail at once with one of them (not logged one by one), and those waiting for an answer are cut. When a check someone waits on is running (Try again, another network, the app in front again), they wait for it; never for the repeated ones, which held up a downloaded movie by 2.6 s (found 2026-12-13). That's what turns 60 s into 5.
- Connecting gets 10 s instead of 30, and a connect timeout isn't tried twice. Reading keeps its 30 s.
- **The downloads' own requests skip this gate** (O7): they use `ApiClient.ungated`. The status page skips it too.
- Images: `_CountingFileService` fails at once as well (`imagesAway`), so posters in the cache show and the rest stay plain blocks until it's back.

### 4.3 Hearing the network change, per platform

`ConnectivityMonitor` sends the network's identity with online/offline, so a change from one network to another counts (§1.2, 1).

| | Today | Change |
|---|---|---|
| Android, phone and TV | default network callback, one bool | also send the default network's handle (`MainActivity.kt`), same 1.5 s debounce |
| Linux | `/proc/net/route` every 2 s, one bool | also the default route's interface and gateway |
| Windows | `GetBestInterface` every 2 s, one bool | also the interface's index. Two Wi-Fi networks can share one: the 60 s check covers it |

The downloads keep reading only online/offline from it, exactly as now, plus §4.8.

### 4.4 The messages

| State | Status page | Message |
|---|---|---|
| `noNetwork` | not asked | **You're offline.** |
| `unreachable` | unreadable, and its name can't be looked up (asked again after 30 s) | **No internet.** You're connected, but nothing is getting through. |
| `unreachable` | unreadable, its name found (the page is only slow) | as the next line |
| `unreachable` | readable, all well | **Cinemana can't be reached from this network.** It only works on Earthlink. If you use a VPN, turn it off. |
| any | says it's down | **Cinemana is down right now. Try again later.** (as today) |

With downloads, a second line: "Your downloads still play." "No internet" needs the name to fail too: one slow answer from the status page isn't proof (seen on the phone, just after it changed to mobile data). The Earthlink message claims only what's true in an unreported outage too, so it shows at once, while the status page is still being asked (over 1 s on mobile data), and changes only if the page says something else. `errorMessage` gets the same texts, so a row, a page, a snackbar and the player all say the same thing. Both languages in the ARB files; the owner reads the Arabic.

### 4.5 Offline Home

Shown when Cinemana can't be reached **and Home has nothing loaded** (`offlineHomeProvider`, `home_providers.dart`, for the TV too). From top to bottom:
1. The message and **Try again**, where the hero goes: the reason as a headline in `displayLarge` (`awayMessage`: "Can't reach Cinemana"), the rest and "Your downloads still play." under it, in line with the rows. The button shows the loader while it asks.
2. **On this device** (`savedTitlesProvider`)**:** the finished downloads as a poster row, the last watched first, then the last added, with the quality or "3 episodes" under the title. A movie plays, a series opens its downloaded episodes inside Home's tab. See all opens Downloads; a long press or a right-click is the Downloads tab's menu. Left out when there are none.
3. **Continue watching:** the downloaded ones first. The others stay, with "Needs a connection" where the time left goes; a tap says the message instead of opening a player that can't play.
4. Nothing else: no empty rows.

**Coming back:** Home loads behind it and takes its place once the hero is in. Until then the loader is where the message was, in the same room. The downloads row stays until Home is left (another tab, a page over it), so it doesn't go from under a finger or the focus. If Cinemana answers but Home fails, it's the normal Home with its own errors.

| | |
|---|---|
| Phones, tablets | Pull to refresh is Try again. With a loaded Home it asks first, and takes nothing away when Cinemana can't be reached. Must hold at 2× text, sideways and in Arabic |
| Linux, Windows | Same, in the wide layout, at Home's full width. The message is an `ErrorView`, so F5 and Ctrl+R work. The top bar's search stays |
| **TV** (`tv_offline_home.dart`, its own widgets on the same providers and `OfflineNoticeFlow`) | Zones: message with Try again · downloads · Continue watching. Focus starts on the first download, with the message still above it (`TvZone.withTop`), or on Try again without any. While Home loads, the loader is in the Try again button, which keeps the focus. When Home comes back: from Try again focus goes to Play, anywhere else it stays on its card, and nothing moves (the message has the hero's height). A Continue card that can't play says why in a side panel with OK. No long press: Delete is in Downloads |

### 4.6 Coming back by itself

The providers do it, not the widgets, so the phone, desktop and TV get it together: `ref.orWhenBack(load)` (`reachability_providers.dart`) reloads a provider whose last error was the connection (`ApiException.isConnection`) when Cinemana is back. **A new provider that loads from the API uses it,** and a Try again button goes through `tryAgain`, which checks first. An error Cinemana sent itself isn't tried again. For banners, groups, genres (now knowing they fell back), genre languages, details, episodes, recommendations, people, `pagedMediaProvider` and the Library's refresh. Only what's on screen loads right away; a hidden tab loads when it's shown.

### 4.7 The other pages

| Page | Without Cinemana |
|---|---|
| **Details** | One message, not two; More like this is left out. A downloaded movie plays. A series lists its downloaded episodes under their seasons, from `downloadedEpisodes`. Download says the message at once |
| **Library** | Continue watching as on Home: "Needs a connection" and the message on Play *(built with N3: it's in the card)*. The TV's rows too *(N4)*. Favorites unchanged |
| **Continue watching, Up next** | When the series' list can't load, the next episode comes from the downloads, only if it's really the next one |
| **Search** | Recent searches stay; a search or a genre shows the message at once |
| **Downloads, Settings** | Already work |
| **The player, a download** | Starts at once: no wait when the state isn't `reachable`. Up next starts by itself only the true next episode (same season, the next number); a later one is offered as "Next downloaded: Episode 6" and waits for a press |
| **The player, a stream** | Cut mid-film: the recovery as today, then the message; when Cinemana is back it continues from the same second *(built with N2)* |

How it's built (N5):

- **`seriesEpisodesProvider`** (`details_providers.dart`) is a series' list as its page shows it: the server's, or the downloaded episodes (`savedOnly`) while it can't be loaded. A page that lists episodes uses it, never `episodesProvider` alone. A list already on screen stays when Cinemana goes away.
- **`playOrSay`** (`lib/features/downloads/play_or_say.dart`), `tvPlayOrSay` on TV, plays what can play here and says why at once for the rest. Every Play button outside the player goes through it.
- **The player** opens a downloaded file first and fills in the details, previews and episodes as they come (`_fillIn`), again when Cinemana is back. `offlineWait` is gone. A downloaded episode has no picture of its own, so Up next shows its series' poster. While away it offers only what's downloaded (`savedIds`): the true next counts down as always, a later one is `UpNext.offer` (docs/PLAYER.md §7.7).
- **On TV the list on screen is kept while the focus is on an episode:** when Cinemana is back, the whole season comes once the focus leaves the episodes (O8). What sits above the episodes comes and goes, so they have a key: without it, an answer of the details before the list's rebuilt them and the focus jumped to the season (seen on the TCL).

### 4.8 Downloads

- **On the wrong network,** a network failure becomes "Waiting for connection", as it does offline (`_fail`), not a red failure using up its 12 tries.
- **"Cinemana is back"** resumes the waiting ones and continues the failed ones, through the same path as "network back". So does a change from one network to another.
- A running download is left to the engine and its 90 s watch, as now.
- **The poster is saved with the download,** in the app's own data folder (`AppDirs.data` on desktop, app support on Android), never in the user's video folder. `DownloadsJanitor` removes it with the download. Those already downloaded get theirs the next time Cinemana is reachable.

How it's built (N6), the details in `docs/DOWNLOADS.md` §13.47: `DownloadsRepository` takes `reach` and listens to it; `SavedPosters` (`lib/core/storage/saved_posters.dart`) keeps the posters, and the image cache looks there before the network (`savedImage`), so no widget knows about it. Resume and Retry while Cinemana is away say why (`sayAway`, `tvSayAway`).

### 4.9 Logging

Tag `net`: each change of state with why ("unreachable: no TLS answer in 4 s, network 157"), and each return with how long it was away. Not each check. No network or ISP names.

## 5. Milestones

Each one can be released alone. N1 and N2 already fix the minute of empty boxes and the missing recovery, everywhere.

- [x] **N0 Measure** *(2026-12-13, the phone)*: §1.1.
- [x] **N1 Know it** *(2026-12-13; not tried on Windows or a TV yet, that's N7)*: `Reachability`, the monitor's network identity on the three systems, the API client's gate and timeouts, the messages. *Done when:* on mobile data the phone says why within 5 s. *Measured:* the phone on mobile data, 4.6 s from the launch to the Earthlink message (over 45 s before), unchanged 8 s later; back on Wi-Fi, Home in under 8 s. Linux with Cinemana's addresses silent (a network namespace, §6.2): 4.0 s from the start to the Earthlink message. No network: at once on Linux, and on the phone by the first look at 5 s.
- [x] **N2 Come back** *(2026-12-13)*: the providers reload by themselves. *Done when:* Home fills within 10 s of the Wi-Fi's return, with no tap, on the phone and on Linux. *Measured:* Linux, 1.2 s after the network was back to know it (a 5 s check was due), Home full at the next look. The phone, between 8.7 and 11.8 s after `svc wifi enable`, the Wi-Fi's own joining included. A 4K stream cut on the phone for 2½ min went on from the same second within 8 s. The phone ran a profile build; the release build is N7's.
- [x] **N3 Offline Home** *(2026-12-13; Windows not tried yet, that's N7)*: phones, tablets, Linux, Windows. *Checked:* Linux (no network and a silent Cinemana, English and Arabic): a downloaded movie plays 0.35 s after the tap. The phone (Wi-Fi off): a downloaded movie plays with its subtitles, from where it was left; Home back by itself with the row kept. Tests: `test/features/home/offline_home_test.dart`.
- [x] **N4 Offline Home on the TV** *(2026-12-13)*, with its reachability tests in both languages (`test/tv/tv_offline_home_test.dart`). *Checked on the TCL, its Wi-Fi off (a profile build; the release build is N7's), English and Arabic:* the message and the first download focused within 5 s of opening, the download plays with its subtitles listed, Home back 6–8 s after `svc wifi enable` with the focus kept on its card, and from Try again on Play. The wrong network on the TV is only tested automatically: the phone's hotspot is N7's.
- [x] **N5 The pages and the player** *(2026-12-13; the phone and Windows are N7's)*: Details, Continue watching, Search, the player, Up next. *Checked on the TCL, its Wi-Fi off (a profile build, Arabic), with episodes 4, 5 and 7 of a season downloaded:* the series' page with one message and those three; 5 started by itself after 4; 7 was offered after 5 and still waiting 40 s after the end, and OK played it; a film that isn't here said why; a recent search said why with Try again; the Wi-Fi back with the focus on episode 7, which stayed there while the page filled in. *Linux, Cinemana's addresses silent (§6.2), phone, desktop and TV sizes:* the same, the file ready 0.6 s after Play. Fixed from the TV: the focus jump above, and the focus leaving Play now for the replay button when an episode ended during the countdown. Tests: `test/features/offline_pages_test.dart`, `test/tv/tv_offline_pages_test.dart`, `player_controller_test.dart`.
- [x] **N6 Downloads** *(2026-12-13; the phone and Windows are N7's)*: waiting on the wrong network, back with Cinemana, saved posters. *Checked on Linux with the live CDN, Cinemana's addresses made silent at 20% of a 283 MB episode (`integration_test/downloads_away_test.dart`):* no bytes for 99 s, then "Waiting for connection" with 58 MB kept, and 4 s later the app knew Cinemana was away; once it was known to be back, the download ran again within 0.4 s from those 58 MB, and its file verified. Opened again without Cinemana and with the image cache emptied, its poster was there. Found by that run: with the app idle nothing asked Cinemana, so a silent download now makes it look. *Checked on the TCL (a profile build), its Wi-Fi off and on the phone's hotspot:* downloads wait and continue by themselves, the earlier ones got their posters at the next start, a fresh start on the hotspot says why in 4 s, a downloaded film plays there with its subtitles, one that isn't here says why, and Home is back with its focus kept. Woken from sleep with the Wi-Fi 4 s late: Home stayed as it was. The release build, installed over the owner's: started without Wi-Fi it shows the Offline Home and its downloads with their posters, a series' episodes open, and Home comes back by itself (playing a download wasn't tried on that build). It found three faults in the engine and the reconcile, the worst one Android killing the app on the wrong network (`docs/DOWNLOADS.md` §13.48), all fixed. Seen and left: after a film played from a row that puts the last watched first, Back keeps the focus on the place, now another title (R2 of `docs/TV.md` remembers places). Tests: `downloads_repository_test.dart` (*Cinemana out of reach*, *posters*), `saved_image_test.dart`.
- [ ] **N7 Proof on every device:** §6.2, then the owner's sign-off. *Windows 11 (2027-01-01), the app alone blocked by a firewall rule, nothing downloaded: Home said so within 4 s and came back by itself. Left there: the Offline Home with downloads, and a download that waits.* *The phone (2026-12-14, OnePlus 10R, Android 15, a profile build beside the owner's app), English and Arabic.* Wi-Fi off: the Offline Home at once, every tab says why, a downloaded episode plays with its subtitles, the next one starts by itself, a later one is offered and waits; Home was back 0.15 s after the network. A 2.8 GB film cut at 670 MB waited and continued within 1 s. Mobile data: the reason after 4 s, a loaded Home stays, downloads play, Resume says why; the app killed and opened there waited 10 s for a fresh URL and wasn't killed (`docs/DOWNLOADS.md` §13.48); the film verified back on Wi-Fi. In the background the phone freezes the app 5 s after it leaves the screen, so the download went on when it was opened (§12 there). Found and fixed: one slow answer from the status page said "No internet" on mobile data that worked, for as long as a page showed it (§4.4); Up next had no picture for a downloaded episode (its series' poster now). *The TV:* N6's checks, with the release build. *Linux (2026-12-14, a release build in the namespace of §6.2, its routes cut):* a silent Cinemana, no network and no internet each get their own message, "You're offline" within 2 s, and a loaded Home stays. A 4K stream cut for 130 s, once each way, played what it had loaded (about 65 s), said why, and went on from the same second within 1 s of Cinemana's return. `downloads_away_test.dart` passed again (70 MB kept, verified). *Left:* Windows. The phone's checks ran on a profile build, not a release one.

## 6. Tests

### 6.1 Automatic
- `Reachability` under `fake_async`, with the check and the monitor faked: every state, the check's schedule, none in the background, a late answer that ends a wrong "unreachable", network A → B.
- `ApiClient` against a local server that accepts and never answers, and an address that never connects: 5 s, not 60, and the downloads' client isn't gated.
- Offline Home through `pumpApp()`: with and without downloads, both languages, 2× text, desktop width, and back to the normal Home.
- TV: `expectNoTraps` on it, and focus kept through both changes.
- Player with `FakeEngine`: a download starts without waiting, 4 → 6 doesn't start by itself, a stream continues when Cinemana is back.
- Downloads: waiting on the wrong network, resumed by "Cinemana is back", the poster saved and removed.

### 6.2 On the devices (release builds, the activity log open afterwards)

| | No network | Wrong network |
|---|---|---|
| Phone | `adb shell svc wifi disable`, over USB | mobile data (**ask the owner each time:** it uses their data) |
| TV | its Wi-Fi off; adb goes with it, so push a script that does `svc wifi disable`, `input keyevent`, `screencap`, then `svc wifi enable`, and start it with `setsid nohup sh … &` (it lives on without adb), with a second one that only turns the Wi-Fi back on later, in case. Kill that one before the next run, or it ends it early | the phone's hotspot |
| Linux | Wi-Fi off | the phone's hotspot |
| Windows | Wi-Fi off, cable out | the phone's hotspot |

**Linux without touching the real network:** `tool/no_cinemana.sh <bundle>/cinemakom` runs the app in a network namespace (`pasta`, package `passt`) that shares the display, with its own `XDG_*`. In it, Cinemana can be made silent while everything else works, as on mobile data, every server silent ("No internet"), or the whole network taken away; the script's header says how. To run it without a window on the desktop: `sway` with `WLR_BACKENDS=headless` in an `XDG_RUNTIME_DIR` of its own, `grim` for pictures and `wtype` for keys (no mouse there). Send Tab and Enter in separate `wtype` calls: it numbers keys by their order in a call, and Flutter reads the second one as the 1 key. `integration_test/downloads_away_test.dart` runs a real download through it.

On each: open it (seconds to the message), play a download with subtitles, open a downloaded series' page, tap a title that isn't downloaded, reconnect without touching anything (seconds to Home), and cut the network during a stream and during a download. The TV also: wake it from sleep, when its Wi-Fi comes a few seconds late (no flash of Offline Home over a loaded Home).

## 7. Risks

- **A slow Earthlink line taken for "unreachable".** 4 s is 200 times the normal connect, checks go on every few seconds, and any answer ends it (O6). The log shows each one: look at it after the first week.
- **All of Home reloading at once** on return: the API client's limit of 6 requests holds, and only what's on screen loads.
- **The downloads code is proven on devices.** N6 adds an input to it and changes no state or rule; its whole suite runs again, in 4 ranges and in 1.

## 8. Settled (the owner, 2026-12-13)

1. **The message names Earthlink.** Other companies resell it, so some people are on it without knowing, but it's the only thing that helps someone on mobile data.
2. **A download's synopsis and cast aren't saved,** for now. Title, poster, seasons and Play are enough, and it can be added later without redoing anything.
