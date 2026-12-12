# Desktop: making the app feel native with a mouse and keyboard

> **Status (2026-12-01):** K0–K2 done on Linux (§8): the hand cursor and the §4 looks on every clickable thing, no ripple on desktop, our own desktop rail; the owner OK'd them on the AppImage. **K3 built** (§8.4): row arrows and mouse drag, the mouse's back button, reading widths on wide windows; waiting for the owner's check on the laptop. **K4 built** (§8.5): the standard keys, Tab from the rail on every screen, the focus ring for the keyboard only. **K5 built** (§8.6): the window remembered (checked on KDE Wayland, X11 and Hyprland), right-click menus, the player's controls in the §4 looks; waiting for the owner's check. **Windows checked by hand** (§8.8: K2–K5 in English and Arabic, at 100 % and 150 %, two monitors, F5 and Ctrl+R; the suite and CI pass; the minimum size and the placement after a scale change fixed there). **K6:** the frame times under a mouse are recorded (§8.7: nothing over budget on this PC or the laptop). **The top bar** (2026-12-08, §8.10) replaced the rail: the same looks, Tab starts at the bar. **The mouse wheel glides** (2026-12-08, §8.11): 150–200 ms glides, every frame moves; Settings → Help → Frame rate on screen shows the fps; Flutter's Linux engine caps the app at 60 fps (the owner's decision, open, §8.11). **Windows on Flutter 3.50.2 tested** (2026-12-09, §8.12: the test record; two Windows bugs found and fixed; the app draws at the main monitor's rate wherever its window is). **The frame-rate panel stuttered long scrolls on Windows** (2026-12-10, §8.13): fixed; `CINEMAKOM_SMOOTH_WHEEL=0` turns the glide off for comparing. **Left:** the owner's check on this PC, the laptop and Windows; then this plan is done. Tick each box as it's done, with the date. **Read this before changing hover, cursors, clicks, scrolling, shortcuts or the window on Linux and Windows.**

The goal: **on Linux and Windows, Cinemakom feels like a desktop app, not a phone app in a window.** Everything you can click shows the hand pointer and reacts to hover. A click doesn't throw a phone ripple. Rows of posters scroll with a mouse. The keyboard shortcuts are the ones browsers and desktop apps use. On a wide monitor, lines of text don't run across the whole screen. The window opens where you left it.

The layout already adapts (the floating tab bar on phones, the top bar from 600 dp since 2026-12-08, before it a rail; two columns on Details). This plan is about **input and states**, not about rearranging screens.

**Out of scope:** the TV UI (`lib/tv`, its own focus rules in docs/TV.md) and phones. Phones keep their ripples and touch gestures. Hover only exists for a mouse, so nothing changes on a phone, but every change is still checked on the phone screenshots.

## 1. What the owner saw (2026-11-30, this PC and the Omarchy laptop, AppImage)

1. **Clickable things don't change the cursor into a pointer.**
2. **The hover states "look ugly all around".**
3. (Fixed the same day, `7dc8cf9`: the Home hero's Play and Favorite faded with the banner text. Now only the text fades.)

What the code shows (2026-11-30):
- **Cursor.** The hero banner and its bulb pager are bare `GestureDetector`s: no cursor at all. Material buttons and `InkWell` (posters, rows) should already ask for the click cursor, so where they don't on the owner's machines, the cause is still to be found (K0). Possibly Linux/Wayland: the laptop runs Hyprland.
- **Hover is Material's default everywhere.** `hoverColor` is a flat 8% cream wash (`marquee_theme.dart`), painted over the whole box. On a poster that includes the title and caption under it. A click adds an `InkRipple`. DESIGN.md never says what hover or press looks like, so each component gets whatever Material gives it.
- **Rows don't scroll with a mouse.** Horizontal rows (`MediaRow`, the Continue row, credits, season chips) scroll only with Shift+wheel, a trackpad or the keyboard. A mouse drag does nothing (only the hero carousel turns it on).
- **No desktop habits outside the player.** The mouse's back button does nothing. There are no shortcuts for Search, Back or the tabs, and no right-click.
- **Wide windows.** The synopsis, the episode list, Settings and Downloads stretch to the window's width.
- **The window** opens at whatever size the system gives it and doesn't remember anything.

## 2. The owner's decisions (2026-11-30)

Asked one by one:
1. **Poster hover: a ring and a gold title.** A 2 px `velvetStrong` ring around the poster image and the title in `bulb`. The keyboard focus ring stays the 2 px `bulb` ring, so hover and focus never look alike.
2. **Clicks on desktop: no ripple, a press state.** Desktop has no ripple. While it's held down, a control shows a slightly deeper version of its hover colour. Phones keep the ripple.
3. **Scrolling rows: arrows on hover, plus drag.** While the mouse is over a row, round ‹ › buttons appear at its edges and move it one page of posters. The mouse can drag a row too. Shift+wheel and trackpads keep working. **The plain wheel still scrolls the page**, so scrolling down never gets stuck in a row.
4. **Right-click menus: in this plan, last** (K5). Posters get Open / Play / Favorite / Download; episodes get Play / Download.
5. **Keyboard: the standard set.** Ctrl+F and `/` open Search. Esc, Alt+← and the mouse's back button go back. Ctrl+1–5 switch tabs. F5 and Ctrl+R retry a failed page. The player's own keys stay as they are.
6. **Wide windows: cap the parts you read.** Poster rows and grids keep the full width, so a bigger screen shows more posters. The synopsis is capped at about 70 characters a line. The episode list, Settings, Downloads and the Activity log are capped at about 900 dp, start-aligned. *(2026-12-01, after seeing Settings at 2560 wide: Settings is centred instead, its title over it; the others stay start-aligned.)*
7. **The window: remember it, with a minimum size.** It remembers its size, position and maximised state between runs, falling back to a centred default when that monitor is gone. The minimum is about 800 × 560 dp. The system title bar stays.
8. **Windows: checked after each step.** CI's Windows tests run at the end of each step, and K2, K3 and K5 are also tried by hand on Windows. *(2026-12-01: deferred until the owner has a Windows PC; the checks wait in §8.3 and are done together.)*
9. **Sign-off: screenshots first.** K1 styles a few components and shows the owner hover and press screenshots (Linux, English and Arabic). K2 rolls the states out to every screen only after the owner's OK.

The right-click menus, asked one by one (2026-12-01, K5):

10. **A series poster's Play does what Details' Play does:** resume the episode you were on, or the next one after a finished episode, else S1E1. It loads the episode list first.
11. **No Download on a series poster.** Series posters get Open, Play and Favorite; episodes and seasons download from Details (and an episode row's own right-click offers Download).
12. **Downloads rows: the same actions, at the pointer.** On desktop a right-click shows the choices of today's download dialog as the pointer menu. The "…" button and a phone's long press keep the dialog.
13. **Continue cards: Play, Open, Remove.** A right-click on a Continue card (Home's row and Library) offers Play (as a click on Home does), Open (the title's Details) and Remove from Continue watching. *(2026-12-12: also Mark as watched and Download, §5.7.)*
14. **The hero banner gets the poster menu:** Open, Play (what the banner's own Play does: a series' linked episode), Favorite, and Download for a movie.

## 3. The rules (what must always be true)

1. **Everything clickable shows the click cursor** (`SystemMouseCursors.click`) on desktop, and nothing that isn't clickable does. Text fields show the text cursor. A test checks it (§6).
2. **Every clickable thing has four looks:** normal, hovered, pressed and keyboard-focused, all defined in DESIGN.md (§4). Hovered and focused never look the same.
3. **No ripples on desktop.** `splashFactory` is `NoSplash` on Linux and Windows; phones keep `InkRipple`.
4. **Hover only changes colours and borders.** It never changes a size or causes a relayout, and only the hovered widget rebuilds. No shadows, blur, gradients or scaling (DESIGN.md §6). Scrolling stays within the frame budget.
5. **The focus ring is for the keyboard.** It shows only in keyboard mode (`FocusManager.highlightMode` is traditional), never after a mouse click.
6. **One clickable widget.** Cards and rows use the shared `Pressable` (§5.1), not a bare `GestureDetector` or `InkWell`. Buttons, chips and the nav get their states from the theme.
7. **RTL works.** The row arrows swap sides in Arabic, ‹ always moves towards the start, and Alt+← is still Back.
8. **Nothing in `lib/tv`, and no `isTv` branches.** The TV has its own focus look (docs/TV.md).

## 4. The states (to write into DESIGN.md §5 in K1)

A first proposal, to settle with the owner's screenshots in K1. It only uses colours already in DESIGN.md §1, plus `bulbDeep` for a held Play. What was built, with the rows, chips, segments and credits it also covers, is in DESIGN.md §5.

| Component | Hovered | Pressed | Keyboard focus |
|---|---|---|---|
| Poster card | 2 px `velvetStrong` ring on the image, title in `bulb` (decision 1) | ring in `dust` | 2 px `bulb` ring (as today) |
| Filled button (Play) | `bulbBright` | `bulbDeep` (`#DCA53A`, new) | 2 px `cream` ring outside the pill |
| Outlined button / chip | border `cream`, fill `booth` | fill `boothRaised` | 2 px `bulb` ring |
| Icon button (Favorite, back) | fill `boothRaised` | fill `velvet` | 2 px `bulb` ring |
| Text button ("See all") | `bulbBright`, underline | `bulb` | 2 px `bulb` ring |
| List row (Settings, Downloads, episodes, recent searches) | fill `boothRaised`, radius 12 | fill `velvet` | 2 px `bulb` ring |
| Top bar tab (was the rail's item) | name `cream`, pill `booth` | pill `boothRaised` | 2 px `bulb` ring |
| Hero banner | 2 px `velvetStrong` ring, like a poster | ring in `dust` | 2 px `bulb` ring |
| Bulb pager bulb | `creamSoft` | `bulbBright` | — (not focusable; Tab skips it) |
| Player controls | as icon buttons, over the video | as icon buttons | as icon buttons |

Transitions: 150 ms ease-out for state changes (DESIGN.md §3), none with `disableAnimations`.

## 5. Design

### 5.1 `Pressable` (`lib/app/widgets/pressable.dart`, new)

One widget for every card-like or row-like clickable thing: `onTap`, an optional `onSecondaryTap` (right-click, K5), and a builder that gets the current states (`hovered`, `pressed`, `focused`) and draws the look from §4. Inside it:
- A `FocusableActionDetector`: Enter and Space activate it, the focus ring follows rule 5, and `mouseCursor: SystemMouseCursors.click` is set when it has an `onTap`.
- Press tracking from pointer down and up, with no ink.
- Semantics: a button with a label (as `PosterCard` does today).

Its users: `PosterCard`, `ContinueCard`, the hero banner, episode rows, credits, settings rows, download rows, recent searches, choice-picker rows and the bulbs (no focus for these). Buttons and chips stay Material widgets, styled through the theme's `overlayColor`, `backgroundColor`, `side` and `mouseCursor` for each state.

### 5.2 Theme (`marquee_theme.dart`)

- `splashFactory`: `NoSplash.splashFactory` when `isDesktop`, `InkRipple.splashFactory` otherwise (rule 3).
- `hoverColor`: transparent. Each component draws its own hover from §4, instead of the cream wash.
- Button, chip, icon-button and navigation-rail themes get state colours (`WidgetStateProperty.resolveWith`) from §4.

### 5.3 Rows (`MediaRow` and the other horizontal lists)

- **Arrows** (decision 3): a `MouseRegion` around the row. On hover, round 40 dp ‹ › buttons (icon-button style, `booth` fill, `velvet` border) fade in at the start and end edges, over the gutter, centred on the posters. Each moves the row by its visible width minus one poster, 250 ms ease-out. An arrow hides at its end of the list. Desktop only. A paged row loads its next page when the arrow reaches the end, as a scroll would.
- **Drag:** the mouse drags the row once it has moved 8 dp, and a click that moves less stays a click. *As built (K3):* not through `ScrollConfiguration.dragDevices`, as first planned and as the hero did: Flutter's drag slop for a mouse is 1 px, so a click that wobbled a pixel scrolled instead of opening the poster. `MouseDragScroll` has its own mouse-only drag with the 8 dp slop (GTK's drag threshold), driving the same `ScrollPosition.drag` a finger does, and shows the grabbing cursor while it drags. The hero uses it too.
- **The wheel** keeps scrolling the page (decision 3).
- Shared by `MediaRow`, the Continue row, credits, the season and range chips and Genre's language chips: `DesktopRowScroller` in `lib/app/widgets/row_scroller.dart`. *As built (K3):* the arrows are 4 dp from the edge (over the gutter), 36 dp on chip rows; rows of same-width items move by the items fully in view, so the next one lines up with the gutter; chip rows that stop at the gutter put each arrow on a band of the page's colour. The rows only show their first page (`SourceRow`), so there is no next page to load. Tab and screen readers skip the arrows.

### 5.4 Keyboard and mouse back (`lib/app/shell`)

- `Shortcuts` and `Actions` above the shell (desktop only): Ctrl+F and `/` → the Search tab with its field focused; Ctrl+1–5 → that tab; Esc and Alt+← → Back (the same pop as the back button and Android's Back); F5 and Ctrl+R → a `RetryIntent` that the `ErrorView` on screen handles, if there is one.
- `/` and the letter keys never fire while a text field has focus. Esc in a dialog, a menu or a text field does what they do first. The player keeps its own keys (it's above the shell).
- *As built (K4):* `DesktopKeys` (`lib/app/shell/desktop_keys.dart`) around the tabs, desktop only.
  - Ctrl+F and `/` open Search's **first page** (from a title opened in the Search tab too), with the field focused and its text selected. `/` is `CharacterActivator('/')`, so it works on any layout.
  - Ctrl+F, Ctrl+R and Ctrl+1–5 use `LayoutKey` (`lib/app/layout_key.dart`, the player's matcher, now shared), so they work on an Arabic layout too.
  - Esc in a text field leaves the field; the next Esc goes back. Alt+← is Back in Arabic as well (as browsers do). Both go through the router's Back, as the mouse's back button does, so they never quit.
  - F5 and Ctrl+R retry every `ErrorView` in sight: the page on top in the tab showing, not hidden tabs or pages under it. An `ErrorView` can't sit on the focus path, so each one registers itself. While typing, Ctrl+R is left to the field; F5 still retries.
  - Dialogs, menus and the player are routes above the tabs, so their keys come first without anything else to do.
- **The mouse's back button** (`kBackMouseButton`): a `Listener` at the root goes back. The forward button does nothing. *As built (K3):* `MouseBackButton` (`lib/app/shell/mouse_back.dart`) calls the router's own Back (`routerDelegate.popRoute`): a dialog first, then the tab's page, the player. Not the binding's `handlePopRoute`, which ends in `SystemNavigator.pop` and quits the app at a tab's first page. Desktop only: Android turns the button into its own Back.

### 5.5 Wide windows

New constants in `MarqueeSpace`: `measure` (~70 characters of `body`) and `readingWidth` (900 dp). *As built (K3):* `measure` is **500 dp**, not 640: at 640 the synopsis ran 90 characters a line (6.7 dp each in English, measured on the 1920 shot). Settings keeps the 640 it already had. The cap is padding inside a full-width scroll view (`ReadingWidth`), not a narrower scroll view, so the wheel scrolls beside the content too (Settings' old `ConstrainedBox` didn't). Details' synopsis is capped at `measure`. The episode list, Settings, Downloads and the Activity log sit in a start-aligned `ConstrainedBox(maxWidth: readingWidth)`. Rows, grids and the hero are untouched (decision 6). DESIGN.md §8 records each screen's cap.

*Changed 2026-12-11 (the owner):* every page but Home, and the top bar's contents, are at most `pageWidth` (1280 dp), centred (`MarqueeSpace.pageGutter`), and the lists you read are centred in it (DESIGN.md §3).

### 5.6 The window (K5)

- `window_manager` (already used for full screen): `setMinimumSize(800 × 560)`, and the size, position and maximised state saved on close or move (debounced) in `shared_preferences`, and restored before the first frame.
- If the saved position is off every connected display, the window opens centred at the default size.
- **Wayland doesn't let apps place their windows:** on Wayland only the size and maximised state come back, and the compositor (Hyprland, KDE) places it. On X11 and Windows the position comes back too.
- The window never opens full screen, even if it was closed in full screen from the player.
- *As built (K5):* `WindowMemory` (`lib/core/platform/window_memory.dart`, plain Dart over a small `AppWindow` interface; the real one is in `full_screen.dart`, still the only file that imports window_manager). `main` opens the preference store before `runApp` (desktop only), restores the window, and hands the same store to the app. It saves the **content** size (not the frame's, which differs with the title bar), the frame's top-left corner and the maximised state as JSON under `PreferenceKeys.window`, 400 ms after the last move or resize and at once on a close request. A maximised window keeps the size it goes back to. The minimum is the content's on both platforms: Windows applies it to the frame, so there the frame's extra size is added (§8.8). Full-screen and minimised windows are never saved. A saved size is kept between the minimum and the biggest display's work area. A position counts as on a display while at least 120 × 32 dp of the window's top edge (the title bar) is on one; otherwise the window opens centred at 1280 × 720 (fitted to the main display). A save also records whether the whole window, frame included, was on one display (`"in"`); such a window that no longer fits there (a bigger scale, a smaller display) is moved and if need be shrunk into the display holding most of its title bar, while one left partly off screen keeps its place (§8.8). Wayland or X11 is GDK's own choice, read from `GDK_BACKEND` and `WAYLAND_DISPLAY` (`onWayland`). **GTK on X11 forgets a move asked for before the window maps** (§8.6), so after the first frame the window is moved back once if it isn't where it was asked to be (not while maximised). The TV UI on Linux doesn't use any of it.

### 5.7 Right-click (K5)

`Pressable.onSecondaryTap` opens a small menu (`MenuAnchor`, `booth` panel, radius 16, rows in the §4 list-row style) at the pointer. Posters: Open, Play, Add to favorites / Remove from favorites, Download (movies only, decision 11). Episodes: Play, Download. Continue cards: Play, Open, Remove from Continue watching (decision 13). Download rows: their dialog's actions (decision 12). The hero: a poster's (decision 14). Every label is in the ARB files, and it works in RTL. Desktop only; a long-press on phones stays as it is.

*As built (K5):* not a `MenuAnchor`: given a position, it puts the menu's left edge at the pointer even in Arabic. `showContextMenu` (`lib/app/widgets/context_menu.dart`) is a small popup route: a `booth` panel with a `velvet` border, radius 16, 200–320 dp wide, its start corner at the pointer (the top-right one in Arabic), opening to the other side of the pointer where it would leave the window, and upwards near the bottom. Its rows are `Pressable` + `StateLayer`, so they hover, press, show the hand and the keyboard ring like every list row. `Pressable.menu` asks for the rows when it opens (so "Add to" or "Remove from favorites" is current) and opens on a right-click at the pointer, or on the Menu key and Shift+F10 over the focused item with its first row focused. Esc, a click outside or a choice closes it, and the focus goes back to the item. The chosen action runs once the menu has closed, so a dialog it opens (the quality picker, Delete's confirmation) comes on top. Phones never see it: their right-click (a mouse on a tablet) and long press still open the picker.
- Posters and the hero: `titleMenu` (`lib/features/details/title_menu.dart`). Open does what the card's click does (a search result also remembers the search). Download (movies) reads like Details' pill ("Downloaded", "Downloading 40%"), and for a started one opens its download dialog, as the pill does.
- A series' Play (decision 10, `playTitle`) loads the episode list and the series' progress, then plays what Details' Play would (`playTarget`). The load takes a moment with nothing on screen; a failure shows the error in a snack bar.
- Episode rows (Details only, not the player's episode panel): Play and Download (or what the download is doing).
- Continue cards: Play, Open, Mark as watched, Download and Remove from Continue watching (`continueMenu`, `lib/features/library/continue_menu.dart`; Mark as watched and Download added 2026-12-12). Remove and Mark as watched act at once, with Undo in the message.
- Download rows: the same choices as their dialog (`downloadContextMenu`, sharing `_downloadChoices` with `showDownloadMenu`); a series row offers Delete all episodes, which still asks.

## 6. Tests

- **The cursor test** (`test/desktop/cursor_test.dart`, new): for each main screen (Home, Search, Details, Library, Downloads, Settings, a genre) it moves a mouse pointer over the centre of every `Semantics(button: true)` node and checks the active cursor is `click` (`RendererBinding.instance.mouseTracker.debugDeviceActiveCursor`). It runs in English and Arabic, at 1280 × 800.
- **The states:** a widget test per component that hovers, presses and focuses it and checks the colours from §4 and that the focus ring only shows in keyboard mode.
- **Rows:** hovering shows the arrows; an arrow moves the row a page and hides at the end; a mouse drag scrolls without opening a poster; RTL swaps the arrows.
- **Shortcuts:** each key goes where §5.4 says, and doesn't fire while typing in Search.
- **No relayout on hover:** hovering a poster in a row of 20 rebuilds only that card (a build counter).
- **Screenshots:** `screenshots_test.dart` adds desktop shots with a poster, a button and a list row hovered, and a row's arrows showing, in English and Arabic.
- **Frame times:** the scroll perf test on this PC (Linux profile) with the mouse moving over posters stays within budget. *As built (K6):* `integration_test/desktop_perf_test.dart`, its own test (the phone's `scroll_perf_test.dart` flings with a finger), results in §8.7.

## 7. Milestones

### K0: Audit
- [x] Walk every desktop screen with the mouse on this PC (KDE Wayland) and the laptop (Hyprland), in English and Arabic. List every clickable thing: does it show the pointer, and what does hover look like? (2026-12-01: the probe test on every tab, the owner on the laptop; §8.1)
- [x] Find why Material buttons and `InkWell` show no pointer where they don't (our code, Flutter's Linux embedder on Wayland, or the cursor theme), and on Windows. (2026-12-01: Flutter's desktop default, everywhere; §8.1)
- [x] Record the findings in §8 and adjust §4 and §5 if needed. (2026-12-01; §5's changes are listed in §8.1)

### K1: The states, signed off
- [x] Build the §4 states on `PosterCard`, the filled and outlined buttons, an icon button and a settings row (`Pressable` and the theme). (2026-12-01, `7f6f7be`; `test/desktop/states_test.dart`)
- [x] Show the owner the hover and press screenshots (Linux, English and Arabic). Change them until the owner OKs them (decision 9). (2026-12-01: shots 80–89 of `integration_test/screenshots_test.dart` and the sheets `build/screenshots/k1-states-*.png`, then the owner tried the AppImage: "everything looks great but the hover state on a movie genres is a little weird"; the chips were fixed, §8.2)
- [x] Write the final states into DESIGN.md §5 (and rule 3 into §6). (2026-12-01; to change with the owner's OK if needed)

### K2: Rolled out everywhere
- [x] Every card and row on `Pressable`; ripples off on desktop; the theme's state colours on every button, chip and the nav rail; the hero banner and bulbs with a cursor and hover. (2026-12-01, `2d67b70`; §8.2)
- [x] The cursor test and the state tests pass; the phone screenshots haven't changed except where intended. (2026-12-01: `test/desktop/` and the full suite pass; every screenshot compared with the run before: only live data changed, and the rail is pixel for pixel Material's)
- [x] Tried on Windows by hand; a new AppImage on the laptop for the owner. (2026-12-01: the AppImage `v2.0.0-68-g30a6a0b` is on the laptop and this PC, tried by the owner. Windows by hand, at 100 % and 150 %, §8.8)

### K3: Mouse and wide windows
- [x] Row arrows and mouse drag (`DesktopRowScroller`) on every horizontal list. (2026-12-01, `b828562`, `486b0da`, `7650070`; §8.4)
- [x] The mouse's back button. (2026-12-01, `b828562`; §8.4)
- [x] The reading caps (§5.5) on Details, episodes, Settings, Downloads and the Activity log; DESIGN.md §8 updated. (2026-12-01, `486b0da`)
- [ ] Tests pass; tried on Windows by hand; the owner checks on the laptop. (2026-12-01: `test/desktop/rows_test.dart` and `mouse_test.dart`, the full suite passes; checked on the laptop with a virtual mouse, §8.4; the AppImage `v2.0.0-73-gc6ced1e` is on the laptop and this PC for the owner. Windows by hand: done, §8.8. Left: the owner's check on the laptop)

### K4: Keyboard
- [x] The §5.4 shortcuts; the focus ring only in keyboard mode; a sensible Tab order on every screen (the rail, then the page, top to bottom). (2026-12-01, `88be0ba`, `2894f4f`, `581b7c6`; §8.5)
- [x] Tests pass; CI on Windows. (2026-12-01: `test/desktop/keys_test.dart` and `tab_order_test.dart`, run as Linux and Windows, and the full suite pass; checked on the laptop with real keys, §8.5; the AppImage `v2.0.0-82-gbb8b102` is on the laptop and this PC. The suite on the Windows PC and CI's Windows job pass, §8.8)

### K5: Window and right-click
- [x] Minimum size, and size, position and maximised state remembered (§5.6), checked on Wayland, X11 and Windows. (2026-12-01, `f2c9084`, `8e2a67e`: checked on KDE Wayland and X11 (XWayland) on this PC and on Hyprland, §8.6; `test/desktop/window_test.dart`; the AppImage `v2.0.0-92-g7392906` is on the laptop and this PC for the owner. Windows, with two monitors and at 150 %: the minimum size and the placement after a scale change fixed, §8.8)
- [x] Right-click menus (§5.7). (2026-12-01, `ae961a7`; `test/desktop/menus_test.dart`, shots 100–102; §8.6)
- [x] Hover and press in the player controls match §4. (2026-12-01, `60b42bc`; `test/desktop/player_controls_test.dart`, shots 56–58)
- [x] Tried on Windows by hand. (2026-12-01, §8.8)

### K6: Proof
- [ ] The hover screenshots and frame times recorded (§6); every box above ticked. (2026-12-01: the screenshots (shots 56–58, 80–102) and frame times on this PC and the laptop are recorded, §8.7; the Windows checks are done, §8.8; every box above is ticked but K3's last, which waits for the owner's check on the laptop)
- [ ] The owner's check on this PC, the laptop and Windows. Then this plan is done and PLAN.md says so.

## 8. Findings

### 8.1 The missing pointer is Flutter's default, not Wayland (2026-12-01)

A probe test (the start of §6's cursor test) moved a mouse over every button on Home, Search, Library, Downloads and Settings at 1280 × 800 on Linux. **Not one of them asked for the click cursor**: the rail, posters, "See all", the hero's Play, genre tiles, filter chips, Library's tabs and every settings row all gave `basic` (the arrow). The search field gave `text`, as it should.

The cause is Flutter itself. Since 3.47 (and `material_ui` 1.11.1, which we import), `InkWell`, every Material button, `IconButton`, chips, menus and dropdowns default to `WidgetStateMouseCursor.adaptiveClickable`, which is the hand on the web and **the arrow on every desktop platform** ("native conventions"). So it is the same on KDE, Hyprland and Windows, and the AppImage isn't involved (it takes GTK from the system).

What that means for the fix (K2):
- **Buttons:** `mouseCursor: WidgetStateMouseCursor.clickable` in the filled, outlined, text and icon-button themes (`ButtonStyle.mouseCursor`), and `ListTileThemeData.mouseCursor`.
- **`InkWell`** has no theme hook: `Pressable` sets the cursor itself (§5.1), which K2 does anyway.
- **Chips** have no theme hook either (`ChipThemeData` has no cursor): each chip passes `mouseCursor`, or the app gets one small chip wrapper.
- **The `NavigationRail`** has no hook at all (its private `_IndicatorInkWell` takes no cursor), and an outer `MouseRegion` loses to the inner one. The rail's items become our own (`Pressable`), which also gives §4's rail states. The phone's `NavigationBar` stays Material.
- **The hero and bulbs** are bare `GestureDetector`s (no cursor); they move to `Pressable`. The player's controls are `IconButton`s, so the theme fixes them.

**The hand works on Hyprland** (2026-12-01): a throwaway Flutter window with a `click`, a `text` and a `basic` zone showed the right cursor in each on the laptop. The laptop sets no cursor theme, so GTK falls back to Adwaita, which has `pointer`. Nothing to change in the AppImage. The owner's walk on the laptop matched the probe: the arrow everywhere but the search field. With K2's AppImage the hand shows on both Linux machines; Windows is still to see (§8.3).

**Hover:** not walked one by one. The code already says what it is: Material's flat 8% cream wash (`hoverColor`) over every whole box, posters' captions included (§1). §4 stands as proposed, for K1's screenshots.

### 8.2 K2 (2026-12-01)

- **`Pressable`** is an `InkWell` with its own hover, press and focus states, not a new gesture widget: the ripple, Enter and Space, and tap slop stay Flutter's. Hover and press only show on desktop; the focus ring only in keyboard mode. **`StateLayer`** draws a row's hover and press over it and nothing in the normal state, so the row's own colour stays on the `Material` below, where phones draw the ripple. The hero banner and bulbs pass `ripple: false`: they never had one.
- **A `Pressable` is its own button node.** Before, a row's tap merged into its parent's node, with the section header above it: a screen reader read "GENERAL Language English" and "EPISODES 01 Episode 1 22m" as one button. The cursor test found it, because that node's centre fell between the header and the row. A `Pressable` without `onTap` (a genre chip with no genre to open) isn't a button.
- **The desktop rail** (`DesktopRail`) replaces Material's on Linux and Windows only (Material's takes no cursor and paints its hover through the ink well). It copies Material's sizes (56 × 32 pills, 44 dp tabs in the extended rail, 232 dp wide); the screenshots of the rail are unchanged pixel for pixel. Tablets keep Material's rail.
- **A settings row rounds only its group's corners** (the owner, 2026-12-02: the hover is rounded where it shouldn't be, on the phone too). Every row's `StateLayer` and ripple had the card's radius on all four corners, so a hovered or pressed row showed rounded notches against the dividers. `SettingsGroup` now tells each row its corners: the first row's top, the last row's bottom, none in between; a row by itself keeps all four. Tested in `states_test.dart` on Linux, Windows and Android. The right-click menu's rows keep theirs: they sit 6 dp inside the panel, an inset highlight.
- **A chip has one border, and hover recolours it** (fixed after the owner's try, 2026-12-01: "the hover state on a movie genres is a little weird"). At first `StateLayer` drew a cream border inside the chip's own `velvet` one; the chip's clip cut it, and the two anti-aliased outlines broke into a dashed line. Now the chip's `Material` is the `Pressable`'s `surface`, built with the states, and its border goes `cream` on hover and 2 px `bulb` for the keyboard (`chipBorder`). Details' genre chips and the filter chips; tested in `states_test.dart`, shots 87 and 89.
- **The hero holds while the mouse is over it,** as it does under a finger, so a banner doesn't slide away while you aim at it (DESIGN.md §5). Not in §4 at first; added with the banner's hover.
- **The cursor test checks tap targets, not only buttons:** Material's rail tabs have a tap action and no button flag, and the first version of the test passed them by.
- **The screenshot test's first case had been failing** since the default quality became 2160p · 4K (it tapped a text that now shows twice). Fixed in `0761b0a`.
- **The player:** its icon buttons get the hand from the theme, and the seek bar shows it too. Hidden controls are under `IgnorePointer`, so the cursor still hides with them. A click on the video itself keeps the arrow: it pauses, it isn't a button.

### 8.3 Windows, deferred (2026-12-01)

The owner has no Windows PC at the moment (maybe from 2026-12-02). Nothing Windows-specific was written: the code checks `isDesktop`, which is Linux and Windows alike, and the desktop tests (`test/desktop/`) run once as Linux and once as Windows (`TargetPlatformVariant`). What they can't show is the real Windows embedder drawing the cursor and the window. When a Windows PC is there, in one go:

1. `fvm flutter pub get`, then `fvm flutter analyze` and `fvm flutter test` (the whole suite, `test/desktop/` included).
2. CI's Windows job: push, then `gh workflow run ci.yml` (it doesn't start on pushes to `main`).
3. By hand, `fvm flutter run -d windows` (or the installer from `tool/build_windows_installer.ps1`), English and Arabic, at 100% and 150% scaling: the hand on the rail, posters, the hero and its bulbs, rows, chips, buttons and the player's controls; the text cursor in Search; hover and press as DESIGN.md §5; no ripple; Tab shows the ring and a click doesn't; the hero holds under the mouse. K3: the row arrows (and their mirror in Arabic), a mouse drag in a row and on the hero, the mouse's back button (Windows sends it as `XBUTTON1`), the wheel over a row scrolling the page, and the reading widths on a wide window. K4: each §5.4 key, also with an Arabic keyboard layout (Ctrl+F, Ctrl+R, Ctrl+1–5); Tab from the rail through a page; the ring after Tab and gone after a click.
   K5: the window's minimum size; resize, move, maximise, close and open again (the size, the position and maximised come back), at 100% and 150%; with a second monitor, close it there, unplug it, and it opens centred on the first; full screen from the player (`F`), close with Alt+F4, and it opens normal. A right-click on a poster, the hero, an episode, a Continue card and a download row, in English and Arabic (the menu opens towards the start); the Menu key and Shift+F10 on a focused poster. The player's controls: hover and press on the back, seek, Play and the chips.
4. Tick K2's last box, and from then on decision 8 as written (CI on Windows at the end of each step, K3 and K5 by hand too).

### 8.4 K3 (2026-12-01)

- **Flutter's mouse drag slop is 1 px** (`computeHitSlop`: `kPrecisePointerHitSlop` for a mouse, whatever `DeviceGestureSettings` says). With the plan's `dragDevices` a click that moved one pixel scrolled the row instead of opening the poster. The hero had exactly that: a click that wobbled 3 px turned the page (`test/desktop/shell_test.dart` fails on the old hero). `MouseDragScroll` fixes both with an 8 dp slop (§5.3).
- **The binding's Back quits the app on desktop:** `WidgetsBinding.handlePopRoute` falls back to `SystemNavigator.pop` when nothing pops, and Linux and Windows quit on it. The mouse's back button goes through the router instead, which says "nothing to pop" and stops (§5.4; tested: no `SystemNavigator.pop` at a tab's first page).
- **Rule 4 for rows:** the first version rebuilt the whole row when the mouse came onto it (its `setState`), so every visible poster built again. The arrows now listen to a `ValueNotifier`; a test counts the rebuilds (only the arrows and the item under the mouse).
- **The plain wheel** already scrolled the page over a row: a horizontal list takes only Shift+wheel (Flutter's `pointerAxisModifiers`). Tested, so it stays that way.
- **`measure` is 500 dp** (§5.5): 640 gave 90 characters a line.
- **On the laptop (Hyprland 0.56, AppImage `v2.0.0-73-gc6ced1e`), with a virtual mouse** (`tool/virtual_mouse.py`: real button, motion and wheel events through libinput, Hyprland and GTK): hovering a row shows › and the poster's hover; › moves the row to its end with the last poster at the gutter; a drag scrolls the row back without opening anything; a click that moves 3 px still opens the poster; the side (back) button goes from Details back to Home with the row where it was, and at Home it, and the forward button, do nothing (the app stays open); the plain wheel over a row scrolls the page. So GTK's button 8 reaches Flutter as `kBackMouseButton`. With the pointer within about 24 dp of the window's edge, the page's scrollbar shows: Flutter's own desktop scrollbar, not the arrows.
- **Screenshots compared with K2's** (every shot, pixel by pixel): the phones and TV unchanged but for live data, and Details' genre and season chips 2 dp smaller. That is the chips back at their size from before K2: K2's `StateLayer` hover border padded them by 1 dp a side until the chip fix (`30a6a0b`) removed it, and K2's comparison missed it. Intended changes: the › on a hovered row, Settings at 640 on a tablet (it was 672 there), the Arabic synopsis at 500 dp, and Settings' scrollbar at the window's edge (its scroll view is full width now).
- **Tests:** `test/desktop/rows_test.dart` (the arrows: hover, paging by whole items, the end, a second click while it moves, Reduce motion, RTL, a list that grows, not in Tab or semantics; the drag, the slop, RTL drag, the grabbing cursor; the wheel; the band; phones), `test/desktop/mouse_test.dart` (every horizontal list in the app scrolls with a mouse, in English and Arabic; a Home row pages by whole posters; the back button over pages, a dialog and the player, never quitting, the forward button, Android; the caps and the wheel beside them). Each check was seen failing against a broken version of the code. Screenshots 90–99 (`screenshots_test.dart`): the arrows at 1280, the caps at 1920, in English and Arabic.

### 8.5 K4 (2026-12-01)

- **Flutter counts a mouse as a keyboard for the focus ring.** The automatic `FocusHighlightStrategy` turns `traditional` on any mouse event, so a ring that Tab left on a poster stayed lit while the mouse clicked elsewhere (rule 5 said "never after a mouse click"). `DesktopKeys` now sets the strategy itself: a key press (not a modifier alone) shows the rings, a click or touch hides them. Material buttons and `Pressable` both follow it. A catch for later: Flutter's `Slider`, `Switch`, `Checkbox` and `Radio` hover only in `traditional` mode, so after a click they would show no hover until a key is pressed. The app uses none of them outside the TV UI; one added on desktop needs its own hover.
- **Showing a tab again lost the keys.** go_router's tabs are an `IndexedStack`, which excludes the hidden ones from focus. Going back to a tab that was already open dropped the focus to the page around the tabs, above `DesktopKeys`, where no shortcut worked (a first visit was fine: its page takes the focus). `DesktopKeys` puts the focus back inside the tabs when it falls above them.
- **A stray ring on the rail** (found on the laptop with real keys): Tab through the rail into the page, then switch tabs, and the rail's Settings tab lit up. The page hid with the focus in it, and Flutter handed the focus to the last thing focused outside it. Before a switch (a key or a click), the focus now moves from the page to the page area itself (`DesktopKeys.leavePage`), so nothing in particular has it and Tab starts at the rail; a rail tab activated with Enter keeps it.
- **On the laptop with real keys** (Hyprland 0.56, AppImage `v2.0.0-82-gbb8b102`, keys sent with `wtype`, a Wayland virtual keyboard, through GTK): six Tabs ring the hero banner, so the rail comes first; Ctrl+F focuses Search and typing searches; `/` while typing goes into the text; Esc leaves the field; Ctrl+1 and Ctrl+3 switch tabs with no ring left on the rail; `/` from Home comes back to the field with its text selected; Enter opens a poster, Alt+← comes back with the ring on it, and ↓ goes to the next row; on Settings, Enter opens the Language dialog and Esc closes it with the ring back on its row. Hyprland takes none of these keys.
- **Tab starts at the rail** (*since 2026-12-08 the top bar: Home, Library, Downloads, the search field, Settings*, §8.10): with nothing in particular focused (at the start, after a tab switch, after Esc leaves a text field), Tab goes to the rail's first tab; the page's route is a scope, so the rail comes first and then the page. Traversal groups turned out unnecessary (removing them broke nothing). On an empty page (an empty Downloads) Tab used to stop on the page itself, where nothing showed; now it goes round the rail.
- **Back brings the focus back:** Enter on a poster opens it, and Esc or Alt+← returns to the same poster with the focus on it (each page's scope remembers its focused child).
- **Rows:** Tab goes along a row one poster at a time and scrolls it; the row's arrows are never a stop. The arrow keys (Flutter's directional focus) move along a row and to the same column of the next or last row (tested).
- **Tests:** `test/desktop/keys_test.dart` (every key; typing; Esc and a dialog; the arrow keys between rows; the player's own keys; retry in sight only, and while typing; phones; Tab from the rail in English and Arabic; Shift+Tab; never into a hidden tab or a row's arrow; Enter and the focus coming back; the ring after a key and a click) and `test/desktop/tab_order_test.dart` (every screen, both languages: the rail, then the page top to bottom along the reading direction, every stop in sight, round to the rail; the empty page). Each check was seen failing against a broken version.

### 8.6 K5 (2026-12-01)

- **window_manager 0.7 (0.6 before 2026-12-02) measures in logical pixels on both platforms** (nativeapi: GTK's units on Linux, the physical size divided by the monitor's scale on Windows), so a saved size means the same on a monitor with another scale. The content size is saved, not the frame's: the title bar's height differs between Wayland's client-side decorations and X11's.
- **GTK on X11 forgets an early move.** `gtk_window_move` on the realized but unmapped window (the runner realizes it before Dart runs) is queued and then lost: the window mapped at (0, 0) every time. Moving it before or after the resize made no difference; moving it once it is shown works. So `WindowMemory.afterShown` moves it back after the first frame if it isn't there (the window can be seen jumping for a frame on X11). Windows keeps the early move (nativeapi moves the hidden HWND), so it does nothing there. Maximise before the first frame works on both (nativeapi keeps a pending maximise for the runner's own `ShowWindow`).
- **XWayland at a scale:** on this PC (KDE, 125 %) an X11 window works in physical pixels, so the same 800 × 560 minimum is 640 × 448 of KWin's logical pixels, and a size saved under Wayland comes back 1.25× smaller under X11. That's the session, not the app: on a real X11 session the units agree. Nobody switches backends day to day.
- **On this PC, KDE Plasma 6** (driven with KWin scripts: `frameGeometry`, `setMaximize`, `fullScreen`, `closeWindow`): Wayland: the first run is 1280 × 720 with an 800 × 560 minimum (a resize to 500 × 300 stops at 800 × 560); resized to 1000 × 650, closed and opened: 1000 × 650, placed by KDE; maximised, closed: opens maximised, and un-maximising gives 1000 × 650; full screen, closed: opens normal at 1000 × 650. X11 (`GDK_BACKEND=x11`): moved to (300, 120), closed and opened: (300, 120) and its size; a saved position at x = 6000 (off the only monitor) opens centred at the default size; maximised comes back maximised.
- **A finding the tests then caught:** after opening centred (off every display), maximising saved the old off-screen position again, because the memory still held the saved placement rather than the one used. It now holds what it placed (tested).
- **Hyprland tells every window it is maximised** (found on the laptop, Hyprland 0.56, with `hyprctl` and a real mouse and keys): GTK reported the tiled window, and a floating one, as maximised. So the first run saved "maximised", the next asked to be maximised, and a floating window then opened at the monitor's size and never had its size saved. On a tiling Wayland compositor (Hyprland, Sway or niri, known by the socket each announces: `onTilingCompositor`) the maximised flag is now ignored: the real size is saved and the window is never maximised. Tiled, the compositor sets the size anyway; floated, Hyprland places it at the monitor's size, its own choice. Checked there after the fix: the tiled size is saved (1896 × 1026, not maximised); floated and resized to 1000 × 650, that's saved; resizing below the minimum stops at 800 × 560; full screen from the real player (`f`) then closing keeps the earlier size, and the app opens tiled, not full screen. A real right-click opens the poster menu (with the row's hover) and the Continue card's; six Tabs, then the Menu key, open the hero's menu (a series: no Download) with Open ringed, ↓ moves the ring, and Esc closes it with the ring back on the banner.
- **The menu isn't a `MenuAnchor`** (§5.7, as built): with a pointer position it left-aligns even in Arabic.
- **A context menu's focus:** opened with the mouse, no row is focused (the route's scope is), so ↓ starts at the first row and nothing shows a ring; opened with the Menu key or Shift+F10, the first row is focused and ringed. Esc gives the focus back to the poster.
- **The player's controls** had their own `styleFrom` styles, which beat the theme: their hover was Material's flat wash (and the bulb Play's press a 10 % darkening). `playerButtonStyle` gives each kind DESIGN.md §5's looks on desktop; phones keep theirs.
- **Tests:** `test/desktop/window_test.dart` (restore and save over a fake window: first run, size and position, Wayland, maximised, off a display, partly off, too big or too small, the debounce, a close, full screen from the player, minimised, damaged values, the X11 move back, GDK's backend choice), `test/desktop/menus_test.dart` (each menu's rows and actions, a series' Play from its progress, the pointer and the edges in both directions, the looks, the keys, the hero, episodes, Continue, Downloads, a search result, phones), `test/desktop/player_controls_test.dart` (hover, press, ring, the hand and no wash for each kind, phones). All run as Linux and Windows, and each check was seen failing against a broken version (40 mutations). The screenshots (shots 56–58, 100–102 new) match the K4 run pixel for pixel except live data and clocks.

### 8.7 K6: frame times (2026-12-01)

`integration_test/desktop_perf_test.dart` (profile, live API, the app's real settings and library, nothing changed): one mouse for the whole run, with real wheel, hover and button events. Scenarios: the wheel scrolling Home 30 notches down and back with the pointer in the page's gutter (nothing to hover: the control) and then over the posters (each one hovers as it passes under); the pointer swept across a row of posters three times; the row's › and ‹ four times each; eight right-click menus opened and closed; 80 wheel notches down the Featured grid (new pages and posters). Budget 16.7 ms: Flutter draws at 60 Hz on both machines. Raw numbers in `build/perf/desktop-pc.json` and `desktop-laptop.json`.

| Scenario | This PC (NVIDIA): UI p99 / max, raster p99 / max (ms) | Laptop (Intel): UI p99 / max, raster p99 / max (ms) |
|---|---|---|
| Home wheel, pointer in the gutter | 4.0 / 4.1, 6.7 / 10.5 | 5.3 / 5.6, 2.8 / 3.3 |
| Home wheel, pointer over the posters | 3.8 / 4.0, 1.8 / 2.7 | 5.4 / 5.7, 2.1 / 3.5 |
| A row swept with the pointer | 0.8 / 1.7, 1.3 / 2.6 | 0.9 / 2.5, 1.6 / 2.8 |
| The row's arrows | 0.6 / 0.9, 1.5 / 3.3 | 0.8 / 2.4, 1.7 / 2.9 |
| Right-click menus | 1.3 / 1.5, 1.7 / 3.2 | 1.5 / 2.1, 1.6 / 3.1 |
| Featured grid, wheel, over the posters | 3.6 / 4.1, 1.4 / 1.7 | 7.2 / 10.4, 2.4 / 2.8 |

**No frame went over budget, on either machine.** Hover costs nothing measurable: the wheel over the posters is within a few tenths of a millisecond of the wheel over the gutter (rule 4: only the hovered card rebuilds, `states_test.dart`). The slowest frames are new pages of the grid being built, not hover. The first runs found two mistakes in the test, not the app: Home's first row on a used install is Continue watching (cards, not posters), and a used install has no language screen, so "tap the first filled button" played the hero.

### 8.8 Windows, first checks (2026-12-01)

The owner's PC (Windows 11 Pro 25H2, Ryzen 5 9600X, RTX 5070, 1920 × 1080 at 100 %), driven over SSH from this PC: `tool/windows_remote.sh HellBlack@192.168.0.70 STEP...` runs `tool/windows_input.ps1` (SendInput mouse and keys with scan codes, screenshots with the pointer, the cursor's shape, window rectangles) in the desktop session through a scheduled task. Flutter 3.47.9 through fvm accepts Visual Studio Build Tools **2026** (the project moved to 3.50.1 on 2026-12-02: `fvm install 3.50.1` there before the next build).
- **The suite** (1314 tests) passes on Windows. Its first run found a real bug: a long value overflowed a Settings row (Windows' default download folder is longer); fixed, `49e5b4b`.
- **Checked by hand (release build):** first run centred at the runner's size; the hand cursor on the rail, posters, the hero and its bulbs, Play, Favorite and "See all", the arrow on a row's title and empty space; a poster's hover ring and gold title, and the row's ›; › pages the row, a mouse drag scrolls it back without opening anything, the wheel over a row scrolls the page; a click opens a title and the mouse's back button (XBUTTON1) comes back; right-click shows the menu at the pointer with the row hover; six Tabs then the Menu key open the hero's menu with the ring, ↓ moves it, Esc closes it; Ctrl+F, typing, Esc, `/` with the text selected, Ctrl+3; the window moved by its title bar, closed with Alt+F4 and opened again at the same place.
- **A bug it found, on every platform:** the hero kept turning while the keyboard was on a banner, so the ring slid away with it. It now holds for the keyboard's focus (`f3cdcda`, tested).
- **Second pass, at the PC itself (release build, 100 %):**
  - **The minimum size was short on Windows.** nativeapi applies `minimumSize` to the whole frame there (title bar and borders), while GTK applies it to the content, so the content stopped at 784 × 521 instead of 800 × 560. `_NativeAppWindow.minimumSize` now adds the frame's extra size (outer size minus content size) on Windows; the window now stops at 816 × 599 outside, 800 × 560 inside. The layout holds there (compact rail, the hero stacked).
  - **The window:** resized by its corner, the content size is saved and comes back at the same place; maximised then closed with Alt+F4, it opens maximised, and restoring gives the size and place from before; full screen from the player (`F`) fills the screen, isn't saved, and after Alt+F4 the app opens normal at its old size.
  - **The player's controls:** the hand on back, the chips, seek, Play and the full-screen button; hover and press look as DESIGN.md §5 says (no Material wash); a press dragged off the control doesn't activate it.
  - **Arabic:** the layout mirrors (rail on the right, Settings start-aligned at the right); a hovered row shows its arrow at the left (the end); a poster's right-click menu has its top-right corner at the pointer and opens to the left, and near the window's left edge it opens to the right.
  - **The Arabic keyboard layout** (Arabic 101, set on the app's window): Ctrl+F opens Search and Arabic typing goes into the field; Esc leaves it; Ctrl+3 and Ctrl+1 switch tabs; `/` (Shift+L on that layout) opens Search with the text selected; Alt+← goes back from a title to Home with its scroll kept.
- **A second monitor** (2560 × 1440 at 100 %, left of the 1920 × 1080 one, its top 174 px higher), dragged there by the title bar with real mouse input: closed and opened, it comes back on that monitor at its place; maximised there, it comes back maximised on that monitor, and restoring gives its place there. Dragged to an edge, Windows snaps it (half the monitor, or maximised from the top edge); the app saves what it ends up as. With the window entirely on the second monitor, that monitor turned off ("PC screen only", `DisplaySwitch /internal`, the same as unplugging it for the app): the app opens centred on the first at 1280 × 720. Turned back on (`/extend`), the layout comes back as it was.
  - **A window across both monitors** keeps its place after the one holding most of it goes, while 120 × 32 dp of its title bar is still on a display (§5.6): with 213 px of it on the first monitor, it opened there, mostly off screen but grabbable. That's the rule as built and tested (`window_test.dart`: "a window partly off a display keeps its place"); a window parked half off screen on purpose looks the same to the app. **The owner's decision (2026-12-01): leave it as is.**
- **F5 and Ctrl+R on a failed page**, with the API failing on demand (a temporary build pointed at a local proxy that answers 503 while a flag file exists; not committed): Home with its banner and three rows failed, the API back, F5 reloaded all four (no request before the key); Dunkirk's Details failed, with the app's keyboard on Arabic 101, Ctrl+R reloaded it.
- **CI** on the branch `windows-checks` (run 46722903453): analyze and the tests on Linux, the tests on Windows, all passed.
- **150 % scaling** (2026-12-01, with the owner; Windows applied it to both monitors, so mixed scales weren't tried):
  - **A bug: a window saved at 100 % opened mostly off screen at 150 %.** 1280 × 720 dp of content at (312, 160) is the whole 1920 × 1080 screen at 150 % (1280 × 720 dp), so with its title bar the window was taller than the screen, and it kept its place, sticking out right and down. Two causes. The size was fitted to the biggest display (the 2560 × 1440 one), without the title bar and borders. And the place was kept while 120 × 32 dp of title bar was on screen, the rule for a window parked partly off screen on purpose, which the app couldn't tell from one pushed off by a scale change.
  - **The fix** (§5.6): a save also records whether the whole window was on one display (`"in"`, with 12 dp of slack for Windows' invisible borders). A window saved wholly on a display that no longer fits there is moved, and shrunk if it must, into the display holding most of its title bar, its frame included (`frameExtra`: the title bar and borders on Windows; zero on Linux, where GTK's frame size isn't one). A window saved partly off screen keeps its place, as before, and so does a placement saved before this. The first run and the "monitor gone" fallback fit the main display (the displays now list it first). Tests in `window_test.dart`, with the owner's two monitors at 150 %; each seen failing against a broken version (the first fix fitted the biggest display: the test then had one display and passed, the real app didn't).
  - **Checked at 150 %:** the window saved at 100 % opens at (0, 0) filling the screen exactly (1920 × 1080 with its frame); the minimum is 1222 × 896 physical, 800 × 560 dp of content; resized, moved, closed and opened, it comes back at its size and place; maximised, closed, it opens maximised; full screen from the player, closed, it opens maximised as before; the hand on the rail, the hero, its bulbs, Play and a poster, the arrow on empty space; the rail's, Play's and a poster's hover; a row's › shows and pages the row, then ‹ shows.
  - **Back at 100 %,** the first launch, seconds after the change, opened maximised 1.5 times too big (2904 × 1644); the next launch, with the same saved placement, was right (1936 × 1096), and un-maximising gave the size saved at 150 %. Windows settling after the change, not the app.
- **Settings on a big window** (the owner, 2026-12-01: "the settings page looks bad on big screens", and the values sat "in the middle of the buttons"): the 640 dp column sat at the start of a 2000 px page, and each value with its chevron sat in the middle of its row, the rest of the row empty. The second was `49e5b4b`'s fix for a long download folder: label and value each got half the row, and a short value sat at the start of its half. Now the value sits against the chevron at the row's end and takes at most 55 % of the row before it wraps; and Settings is centred, its title over it (decision 6, the owner's choice). Tested in `mouse_test.dart` (both languages; each check seen failing on the old code), and seen on the 2560 × 1440 monitor in English and Arabic.
- **Still to do on Windows:** nothing but the owner's own check.

### 8.9 The hero title beside the banner (2026-12-01)

On a wide window the hero's text sits beside the banner. Three tries at sizing its title each made it worse: the text grew with the banner (`a1d781d`), a title that needed two lines kept its full size (`32fc5e0`), then a two-line title grew to fill its column (`ab9f57f`). The owner: "short text is spanning 2 lines and looking very big while other titles that are longer are spanning two lines yet are smaller in size, text rendering feels very random".

**The cause was the approach, not the numbers:** every title got its own size, the biggest that filled the space, so the size followed the title's length. A short title that just missed one line came out huge on two, and a long one small. Each new rule moved the randomness around.

**The rule now:** beside the banner, the size belongs to the layout, not to the title.
- Every title is one size: 22 % of the banner's height, in whole pixels (`heroTitleSizeBeside`, `heroTitleSizeFor`). Under the top bar (*2026-12-08*, the page has the window's whole width): 57 px at 1280, 65 at 1440, 89 at 1920, 95 at 2560 at 125 %, 120 at 2560. (With the extended rail it was 45, 54, 77, 84 and 109.)
- A longer title takes more lines: one if it fits, otherwise two, otherwise three, balanced so the lines are about the same length (`fitHeroTitleBeside`).
- Only a title that won't fit three lines is set smaller, just enough to fit, down to 70 %, then "…". Measured with the app's fonts on every width above, that is only "Dr. Strangelove or: How I Learned to Stop Worrying and Love the Bomb" (about 75 %) and a lone 34-letter word.
- The text block (eyebrow, three lines, meta, buttons) stays within the banner's height (2 px over at 1280).
- Under the banner (phones, tablets) the stepped fitter stays as it was.

Tests: `test/features/home/hero_title_test.dart` (every title on its list at five desktop widths: one size, one to three lines; longer titles take more lines, never a smaller size; the size grows with the window), `test/desktop/hero_scale_test.dart` (the app sets every hero title beside the banner at that size; a phone doesn't).

### 8.10 The top bar (2026-12-08)

The rail and Material's bottom bar gave way to the owner's new navigation (DESIGN.md §5): the floating tab bar on phones and **the top bar** from 600 dp. On desktop it keeps this plan's rules:
- **Looks:** the text tabs and the gear follow §4 (hover `booth` / `boothRaised` with a `cream` label, press a step up, a 2 px `bulb` ring for the keyboard only), with the hand cursor (`Pressable`); the search field's border is `velvetStrong` under the mouse. No ripple.
- **Keys:** Tab starts at the bar: Home, Library, Downloads, the search field, Settings, then the page (`DesktopKeys.bar`, `keys_test`, `tab_order_test`). The field's ✕ is no stop: on the laptop with real keys (`wtype`), a field with text made it a sixth one, between the field and Settings. Ctrl+F and `/` go to Search and focus the bar's field; going to another tab (a click or Ctrl+1–5) takes the focus out of it, or `/` typed a slash after Ctrl+1. The route's focus scope takes the focus when a tab is first shown, so the field asks for it again after that frame.
- **The bar stays on screen** (owner, 2026-12-08). It first slid away while the page scrolled down and came back on any scroll up; on the installed AppImage the owner found the scrolling funky (each hide or return moved the whole page by 76 dp), so it stays put like the phone's bar.
- **Wider pages:** posters and the hero now use the window's whole width less the gutters, so a row pages seven posters at 1280 (it was six) and the hero's title grew (§8.9). `test/desktop/mouse_test.dart` measures the reading width from the window's gutter.
- **On the laptop** (Hyprland, a release bundle on its own XDG folders, `vmouse.py` and `wtype`): hover on a tab and the gear (its tooltip), `/` then typing showing the results, Ctrl+1 and Tab ringing the bar's tabs, clicks on a tab and the field: as designed, except the ✕ stop above (fixed).
- **Tests:** `test/app/shell/top_bar_test.dart` (geometry, each state, Search in the bar, room from 600 to 1920 dp at 1× and 2× text in both languages, the ring, the bar staying put while the page scrolls, tablets) and the desktop tests above.

### 8.11 The mouse wheel glides (2026-12-08)

The owner: "scrolling using the mouse feels awful on desktop" (phones and the touchpad were fine). Flutter moves a list by a whole notch at once (`ScrollPosition.pointerScroll`), with no motion between. `SmoothWheel` (`lib/app/widgets/smooth_wheel.dart`, around every page in `app.dart`) keeps Flutter's choice of what scrolls and how far (nested rows, Shift for sideways, the ends, page snapping) and changes only the motion: before a frame shows the jump, the list goes back and glides there. Notches during a glide add up to their sum. Only a mouse wheel: the touchpad's gestures and other wheel listeners (the player's volume) are unchanged. The glide doesn't block the pointer, so hover keeps working; a drag, the scroll bar or a key replaces it.

**Second round (same day).** The owner: better, "but still not as smooth as I want it to be", on the laptop and this PC. Measured frame by frame, in the app (a profile probe recording each frame's position) and off the screen (`tool/screen_motion.py` on a recording, with real wheel events through uinput):

- **A frame stood still at every notch.** Flutter ends the running glide on each notch, and the new one's first frame moved 0 px. In a fast spin (12 notches 40 ms apart) 11 of 43 frames stood still; slow notches (120 ms) had one per notch, on both machines.
- **The speed jumped at every notch.** Each frame covered a share of what was left (`settle` 40 ms), so each notch started at full speed and died away: 27, 18, 12, 8, 5, 3, 0, then 27 again. The eye reads that as a lurch per notch.
- **Flutter draws 60 frames a second on Linux, whatever the screen.** Its Linux embedder has no vsync: frames come from a fixed 60 Hz timer (`VsyncWaiterFallback`), presented without waiting for the screen. On this PC's 200 Hz screen the app measured exactly 16.67 ms between frames (Firefox on the same screen: 200 fps). On the laptop's 60 Hz screen the timer and the screen drift apart, so now and then a frame is shown twice. This is the same cause as the video hitch (docs/PLAYER_PERF.md §2); the video escaped it through its own layer, the rest of the UI can't without a different engine.

Now the glide is Firefox's for the wheel (`ScrollAnimationBezierPhysics`, its default settings): each notch starts a curve from where the list is shown, at the speed it is already moving, to the new end, easing out into it. A curve lasts twice the recent time between notches, from 50 to 150 ms in this round (150 to 200 ms since the third round, below). Positions come from the frame's time, so every frame moves.

| | still frames, fast spin | still frames, slow notches | frame-to-frame speed |
|---|---|---|---|
| Before (b358304), laptop | 11 of 46 | 1 per notch | 30, 20, 13, 8, 6, 4, 0, 30 … |
| After (99c041c), laptop | 0 of 33 | 0 | 14, 13, 12, 11, 10, 8, 8, 12, 13, 14 … |
| After (99c041c), this PC | 0 of 32 | 0 | the same |

(In-app probe, 60 Hz frames. On screen the laptop agrees: slow notches show no repeated frame. A fast spin into rows not yet built still shows 1 to 4 repeated frames as the new rows and posters come in; over rows already built, none.) Tests: `test/app/widgets/smooth_wheel_test.dart` (every frame moves while notches come and the speed never halves or doubles from one frame to the next; quick notches settle sooner than slow ones; both fail on the first version).

**The frame rate on screen (2026-12-08).** The owner, after the second round: "still feels bad on both machines … can you put the fps on the window at all times". Settings → Help → **Frame rate on screen** (off by default, saved) shows a small panel over every page (`FrameRateHud`, `lib/app/widgets/frame_rate_hud.dart`). It notes each frame the app draws (its time, and whether it already asked for the next one, as an animation under way does) and takes the engine's frame times (`FrameTiming`) for how long each took, so it shows what the app drew, not what the screen showed, and costs next to nothing. Each burst of frames (a scroll, a glide, an animation; frames less than 250 ms apart) shows its frames per second **while something moved**, next to the screen's refresh rate; the usual and longest time between frames and how many came late (over 1.5 times the usual); the longest build and raster; and what the wheel sent (events, pixels each, time between). A pause in which nothing moved is no late frame: the log counts those pauses apart. Each burst is also a `perf` line in the activity log (with the count of each frame gap), so a run can be read afterwards. Release builds get frame times once a second, so build and raster trail by up to a second.

**Third round: "between 46 and 54 fps when scrolling" (same evening).** The owner's own scrolls in the log showed holes of 50 to 233 ms between frames while building and drawing took 5 ms. A trace of the profile app under real wheel events (the VM timeline over the service protocol) settled it: in every hole the UI thread did nothing and no frame was asked for until the next wheel event. They were pauses, not stalls, and the first panel counted them as late frames. Two things came out of it:

- **The glide stopped between strokes.** A finger turns the wheel in strokes (a few quick notches, a lift, again). After quick notches Firefox's curve lasted its 50 ms shortest, so the list stopped dead before each stroke and started again: measured with exact notch and frame times, a third of the frames stood still mid-scroll. Glides now last 150 to 200 ms (Chrome glides 100 to 200 ms). With the same patterns:

| | still frames, strokes | frame-to-frame speed change, strokes / uneven / steady fast / steady slow |
|---|---|---|
| 50–150 ms (before) | 26 of 68 | 0.52 / 0.33 / 0.18 / 0.12 |
| 100–200 ms | 11 of 68 | 0.34 / 0.20 / 0.05 / 0.07 |
| **150–200 ms (now)** | **0 of 68** | **0.21 / 0.11 / 0.13 / 0.07** |
| a spring, 25 rad/s | 0 of 68 | 0.21 / 0.12 / 0.05 / 0.18, but 300 ms behind the last notch |

  (Speed change: the mean change in pixels moved from one frame to the next, over the mean.) It settles about 140 ms after the last notch. Test: strokes flow into one motion (fails on 50–150).
- **The panel now counts only frames that were wanted**, as above. On the release build with real wheel events on this PC, strokes, fast spins and slow notches all read 60.0 fps, 0 late.

So on Linux the app draws every frame Flutter's 60 Hz timer gives it. What is left is that timer: 60 fps on the 200 Hz screen, and frames that don't land evenly on the laptop's 60 Hz refreshes. Only our own engine build can change it (the owner's decision, open).

**Where it stands (2026-12-08, `5e77d69`, the AppImage `v2.0.0-182-g5e77d69` on this PC and the laptop, the panel on in both).** Left:
- [ ] The owner's check of the 150–200 ms glide on this PC and the laptop, with the panel.
- [ ] **The owner's decision on Flutter's 60 Hz timer on Linux**: accept it, or build our own engine (`libflutter_linux_gtk.so` with a `vsync_callback` timed by the screen, shipped in the AppImage and redone at each Flutter upgrade). Recommended: decide after the owner's check. At each Flutter upgrade, look whether the Linux embedder has gained a vsync of its own (`shell/platform/linux`: still `VsyncWaiterFallback` in 3.50.2).
- [x] Windows: the same glide there, with the panel on: it draws at the screen's rate (300 fps on the 300 Hz main monitor), with the caveat in §8.12 (a window on another monitor draws at the main monitor's rate) *(2026-12-09)*
- [ ] The desktop frame times (§8.7) under the 150–200 ms glide. *Windows done (2026-12-09, §8.12): nothing over budget.* Linux left.


### 8.12 Windows on Flutter 3.50.2: the test record (2026-12-09)

Everything changed since §8.8 (Flutter 3.47.9 → 3.50.2, window_manager 0.7.2 and nativeapi 0.6.3, the top bar, the gliding wheel, the frame-rate panel, the quality fallback, the downloads' phase 2) had never run on Windows. **This is the record of what was run, so a later pass only repeats what changed since.** The owner's PC, at the PC itself (not over SSH): Windows 11 Pro 25H2, Ryzen 5 9600X, RTX 5070; the main monitor 1920 × 1080 at **300 Hz**, a second one 2560 × 1440 at **240 Hz** to its left, both at 100 %; sound to the main monitor's speakers (NVIDIA HDMI/DP audio). Branch `windows-flutter-update-testing` from `427a3a9`. Input through `tool/windows_input.ps1` run locally (real SendInput mouse and keys, screenshots, the cursor's shape, window rectangles). Not run, by the owner's choice: the downloads test plan (docs/DOWNLOADS_TEST_PLAN.md) and the download integration tests.

**Before running anything on Windows:** the integration tests and the perf and memory builds use the app's real folders (`%LOCALAPPDATA%\io.github.sharon_xa\Cinemakom` and `%APPDATA%\io.github.sharon_xa\Cinemakom`): copy them aside first and put them back after. They add to the library (Continue watching) and the window placement.

| Check | How | Result |
|---|---|---|
| Analyze | `fvm flutter analyze` | clean |
| The whole suite | `fvm flutter test` | first run 1582 passed, **2 failed: a real Windows bug** (below), fixed `d6c78e0`; then all 1584 pass |
| Player engine | `integration_test/player_engine_test.dart -d windows` | 3 passed; `d3d11va` 4K, 1080p, 720p |
| Player end to end | `integration_test/player_test.dart -d windows` | 2 passed |
| mpv races, offline | `integration_test/media_kit_engine_test.dart -d windows` (ffmpeg from scoop) | 104 passed |
| Quality fallback | `integration_test/quality_fallback_test.dart -d windows` | 4 passed; its teardown failed on Windows (the test's server held its clip open), fixed `6d88bb6` |
| Screenshots | `integration_test/screenshots_test.dart -d windows` | 21 passed; the PNGs (top bar, hero beside the banner, 4K player with styled Arabic subtitles) look right |
| Frame times under a real mouse (§8.7) | `fvm flutter drive --profile -d windows --driver=test_driver/perf_driver.dart --target=integration_test/desktop_perf_test.dart` | nothing over budget, table below |
| Memory, 10 × 4K | release build of `memory_test.dart` `cycle`, run by itself (docs/MEMORY.md §4.1) | T1 +28 MB, T2 +11 MB: pass (docs/MEMORY.md) |
| Picture against sound, cadence | `tool/av_sync.py` on the perf-test build and plain mpv | in sync, as plain mpv (docs/PLAYER_PERF.md V5) |
| Release, zip, installer | `tool/build_windows_installer.ps1` (Inno Setup 6 from winget) | built; checks in docs/PACKAGING.md §4 |

**Frame times (`desktop_perf_test`, profile, live API, the window maximised on the 240 Hz monitor).** The driver judges against 60 Hz: nothing over. The app draws at 300 fps there (3.3 ms a frame, the finding below); the p99s fit that too, except the Home wheel's raster:

| Scenario | UI p99 / max (ms) | raster p99 / max (ms) |
|---|---|---|
| Home wheel, pointer in the gutter | 2.6 / 3.0 | 4.5 / 5.1 |
| Home wheel, pointer over the posters | 2.0 / 3.1 | 2.0 / 2.3 |
| A row swept with the pointer | 0.5 / 1.0 | 1.1 / 1.5 |
| The row's arrows | 0.3 / 1.1 | 1.2 / 1.4 |
| Right-click menus | 0.3 / 0.9 | 1.1 / 1.7 |
| Featured grid, wheel, over the posters | 3.0 / 4.4 | 1.5 / 4.4 |

**Checked by hand (the release build, the owner's real settings and library):**
- **Start:** opens maximised on the 2560 monitor where it was saved, the whole window drawn (Flutter 3.50.0's quarter-window bug is Linux-only). Alt+F4: no process left.
- **Cursors** (read from Windows): the hand on the tabs, the gear, Play, a poster and a Continue card; the text cursor in the search field; the arrow on empty space and over the playing video.
- **Hover:** a tab's cream label on `booth`; a poster's ring and gold title. A row that fits the window shows no arrow (Home's rows hold about 12 posters: on a 1920 or 2560 window they all fit).
- **Keys:** Ctrl+F then typing shows results; Esc leaves the field; Ctrl+3 is Library; Ctrl+1, then Tab twice rings the Library tab; a click hides the ring. A click opens a title; the mouse's back button (XBUTTON1) comes back to Home with its scroll kept.
- **Right-click** on a poster: the menu at the pointer; Esc closes it.
- **The player:** the hero's Play opens 4K (`d3d11va` in the log); `F` fills the monitor without a title bar; Space pauses; → jumps 10 s; Esc leaves full screen (back to maximised), Esc again leaves the player.
- **Arabic** (switched live in Settings, on the 1920 monitor): the bar, Settings and the rows mirror, "See all" at the left; a poster's menu opens leftwards with its top-right corner at the pointer; in a narrower window the row's arrow is at the left end, pages the row, then the back arrow shows at the right.
- **The Arabic keyboard layout** (Arabic (Iraq), Alt+Shift on the app's window): Ctrl+F, then Arabic typed with real keys goes into the field and finds titles; Esc; Ctrl+3; Ctrl+1; Shift+L (`/` on that layout) opens Search with the text selected.
- **The window:** restored from maximised it comes back at its saved restored size; dragged by its corner it stops at 816 × 599 outside (800 × 560 dp inside, as §8.8); dragged larger, Windows snaps it to the full height near the screen's bottom edge (Windows' own snap); closed with Alt+F4 and opened again, the same rectangle (1084 × 1087 at 841, 0).
- **The frame-rate panel** (Settings → Help): logs each burst, the wheel's events matched to it.

**Bugs found and fixed:**
- **Deleting a download while it shows "Checking" left the video on disk** (`d6c78e0`; Windows only). Cancelling a check killed its isolate at once, so the file it was reading stayed open, and Windows can't delete an open file: the row went, the multi-gigabyte file stayed (the delete's error was taken for "already gone"). A cancel now asks the check to stop between two reads and waits until the file is closed (2 s at most, then the old kill); the repository waits for it before deleting or restarting. Found by `file_check_test.dart`, which now checks a cancel mid-read too.
- **`quality_fallback_test`'s teardown** (`6d88bb6`): its little HTTP server left the clip open under responses cut off by its forced close; Windows refused to delete the temp folder. Test-only.
- **`tool/serve_video.py` sent nothing on Windows** (no `os.sendfile` there): it now falls back to a read loop. Also on Windows: Python's server binds a port another one already holds (`SO_REUSEADDR`), so stop an old server before starting a new one.

**A finding, not fixed (Flutter's Windows embedder):** the app draws at the **main** monitor's refresh rate wherever its window is. On the 240 Hz monitor the panel reads "300 fps · screen 240 Hz" (frames 3.3 ms apart); on the 300 Hz main monitor, 300 fps. Nothing is late or skipped, and the video's cadence on that monitor is within a refresh of plain mpv's (docs/PLAYER_PERF.md V5), so nothing visible came of it here. It would matter with a 60 Hz monitor beside a faster main one: not tried (no such pair here).

**Not repeated this time** (done on 3.47.9 in §8.8, nothing in them changed since but Flutter and window_manager): 150 % scaling, a monitor switched off with the window on it, F5 and Ctrl+R on a failed page (needs the failing proxy build), the hero's bulbs and the player's control hovers, CI's Windows job (run once at the end of the branch, the owner's rule). The TV UI isn't for Windows.

### 8.13 The frame-rate panel made the scrolling it measured stutter (2026-12-10, Windows)

**What happened.** With the panel on (Settings → Help → Frame rate on screen), a long scroll on Windows stuttered: the list stood still for about a quarter of a second, then jumped 150–250 px. The panel was the cause. On Windows the app draws at the screen's rate (§8.12), so 10 s of scrolling at 300 Hz is a burst of 3,000 frames. The panel sums up the running burst every 250 ms, and the sum sorted every gap again for each gap (`late` called `typicalGap`, which sorted a copy each time): O(n² log n). A trace of the profile app (`tool/ui_trace.py`: VM timeline, CPU samples) showed 9 frames of 98–240 ms in one scroll, each spent almost entirely in `FrameRateHud`'s build sorting doubles. On Linux it never showed, because there the app draws at most 60 frames a second (§8.11), so bursts stay small.

**The fix.** The sum sorts once (`late final`), and the wheel events are a list, not a lazy filter read by index. Test: `frame_rate_hud_test.dart`, "a long burst at 300 Hz stays cheap to sum up" (3,000 frames at 3.3 ms: the slowest frame took 140 ms before the fix, about 7 ms after; it fails above 50 ms).

**`CINEMAKOM_SMOOTH_WHEEL=0`** in the environment turns the glide off (`SmoothWheel.enabled`): the wheel jumps a notch at a time, as Flutter does by itself. It lets one build be compared with and without the glide.

**Measured on the owner's PC** (release builds, the window maximised on the 240 Hz monitor, Home, 150 notches sent through SendInput about 125 ms apart). The screen was captured at every refresh (Desktop Duplication, `dxcam`), and each refresh's movement was found by phase correlation (`tool/screen_motion_win.py`; `tool/screen_motion.py` does the same from a recording on Linux):

| Build | refreshes captured | still mid-scroll | largest step | step change / mean | lurches |
|---|---|---|---|---|---|
| before the fix, panel on | 2,619 | the scroll broken into 7 pieces by stalls | **247 px** | 0.8–1.9 | **29** |
| before the fix, panel off | 4,284 | 4 % | 13 px | 0.35 | 0 |
| **the fix, panel on** | 4,258 | **2 %** | **13 px** | **0.26** | **0** |
| the fix, glide off (`CINEMAKOM_SMOOTH_WHEEL=0`) | 113 moves of 100 px in 2,279 refreshes | 95 % (the list stands still between notches) | 100 px | n/a | n/a |

(A lurch: a refresh that moved more than twice the one before plus 4 px. Step change: the mean change in pixels moved from one refresh to the next, over the mean.) With the fix, the panel costs nothing visible: the glide with the panel on is as smooth as before with it off. The panel's own line for that run: 305.5 fps on the 240 Hz screen (§8.12's finding: the main monitor's 300 Hz), 7 late frames of 2,373. Without the glide, each notch is one frame on its own, and the panel doesn't count a lone frame as a burst, so it logs nothing: it can't rate jump scrolling. Only the screen capture shows it: 100 px at once, then nothing until the next notch.

- [x] The panel's sum cheap at any burst length *(2026-12-10)*
- [x] The owner's check on Windows of the release build (`ec33124`, the installer), the panel on: "scrolling feels smooth now" *(2026-12-10)*

### 8.14 A Caps Lock warning at each Shift (2026-12-12, Omarchy)

The app's output says `synchronize_lock_states … caps_lock_state_logic_inferrence
!= STATE_LOGIC_INFERRENCE_UNDECIDED' failed` each time Shift is released. It's
harmless and Flutter's bug (3.50.2, `fl_key_embedder_responder.cc`): the
keyboard option `shift:both_capslock_cancel` puts Caps Lock on Shift's second
level, so a Shift release arrives as a Caps Lock release with no press before
it. Shift still works. Nothing to change in the app.

## 9. Risks

- **Wayland cursors.** Settled (§8.1): the app never asked for the hand, and GTK draws it on Hyprland when asked.
- **Drag vs. tap in rows.** Mouse drag could open a poster by accident, or make a click feel late. The tap slop must hold (tested).
- **Hover rebuilds while scrolling.** A pointer resting on a scrolling row hovers each poster in turn. Only colours change and only one card rebuilds (rule 4), and the perf test checks it.
- **Shortcuts vs. typing.** `/` and Ctrl+R must never fire while a text field has focus (tested).
- **Window restore on a missing monitor**, or on Wayland, which ignores positions (§5.6).
