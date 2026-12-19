<p align="center">
  <img src="branding/app-icon.svg" width="96" alt="Cinemakom logo">
</p>

<h1 align="center">Cinemakom</h1>

<p align="center">
  A free app for watching <a href="https://cinemana.shabakaty.com">Cinemana</a>'s movies, series and anime<br>
  on Android, Android TV, Windows and Linux. In English and Arabic.
</p>

<p align="center">
  <a href="https://cinemakom.com/en/"><b>Download</b></a> ·
  <a href="https://cinemakom.com/"><b>التنزيل بالعربية</b></a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#help">Help</a>
</p>

<p align="center">
  <a href="https://github.com/sharon-xa/cinemakom/releases/latest"><img src="https://img.shields.io/github/v/release/sharon-xa/cinemakom?label=latest" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/sharon-xa/cinemakom" alt="MIT licence"></a>
</p>

> [!IMPORTANT]
> **Cinemana only works on Earthlink internet in Iraq**, so Cinemakom does too. On mobile data, another provider or a VPN, only the videos you've already downloaded will play.

## What you get

- **Up to 4K**, with a default quality you choose.
- **Arabic and English subtitles**, with size and timing controls.
- **Downloads** for movies, episodes or whole seasons, subtitles included. Pause and resume them, and watch offline.
- **Continue watching and Favorites**, with no account needed.
- **Skip intro, next episode, playback speed** and previews on the seek bar.
- **Search** by title, actor, director or writer, and genre pages you can sort and filter.
- **A separate TV interface**, made for the remote.
- **No tracking, no ratings, no censorship.** [More on these choices](#good-to-know).

## Install

The easiest way is **[the website](https://cinemakom.com/en/)**: pick your device, and it gives you the right file and the steps.

Or take the file from the [latest release](https://github.com/sharon-xa/cinemakom/releases/latest):

| Your device | File to download |
|---|---|
| Android phone or tablet | `…-android-arm64-v8a.apk` |
| Android TV, Google TV, or an old 32-bit phone | `…-android-armeabi-v7a.apk` |
| Windows (64-bit) | `…-windows-x64-setup.exe` |
| Linux (64-bit) | [one command](#linux), or `…-linux-x64.AppImage` |

There's no app for iPhone, iPad, Mac or Apple TV: on those, use the web version at [watch.cinemakom.com](https://watch.cinemakom.com) in the browser (like the apps, it works only on Earthlink).

### Android phone or tablet

Open the APK you downloaded. Android asks you to allow installing apps from your browser or file manager: allow it, then install. To update, install the new APK over the old one. Your library and downloads stay.

> **Still on v1.0.0?** Uninstall it once before installing a newer version, because it was signed with a temporary key. Uninstalling removes its library.

### Android TV

On the TV, open `cinemakom.com/tv` in its browser or in the *Downloader* app. If the APK won't install, try the `arm64-v8a` one.

<details>
<summary>Install from a computer with adb</summary>

Turn on wireless debugging on the TV, then run:

```bash
adb connect <tv-ip>:<port>
adb install -r cinemakom-<version>-android-armeabi-v7a.apk
```
</details>

### Windows

Run the installer. It doesn't need admin rights.

The installer isn't signed, so Windows may say **"Windows protected your PC"**. Click **More info**, then **Run anyway**.

To update, run the newer installer. Your library and downloads stay.

<details>
<summary>Portable version and uninstalling</summary>

- **Portable:** extract `cinemakom-<version>-windows-x64.zip` and run `cinemakom.exe`. Nothing else is needed.
- **Uninstall:** Settings → Apps → Installed apps. It asks before deleting your library, and never deletes your downloaded videos.
</details>

### Linux

Run this to install it, and again whenever you want to update. It doesn't need `sudo`:

```bash
curl -fsSL https://github.com/sharon-xa/cinemakom/releases/latest/download/install.sh | bash
```

Then open Cinemakom from your app menu. You need a distro from 2024 or later, such as Ubuntu 24.04, Debian 13, Fedora 40 or Arch. Only Wayland is supported, not X11.

<details>
<summary>AppImage and uninstalling</summary>

- **AppImage:** download it, then run `chmod +x cinemakom-*.AppImage && ./cinemakom-*.AppImage`. [Gear Lever](https://flathub.org/apps/it.mijorus.gearlever) and AppImageLauncher can keep it updated.
- **Uninstall** (your library and downloads stay):
  ```bash
  curl -fsSL https://github.com/sharon-xa/cinemakom/releases/latest/download/install.sh | bash -s -- --uninstall
  ```
</details>

## Screenshots

### Phone

<table>
  <tr>
    <td width="33%"><img src="docs/screenshots/phone-home.webp" alt="Home on a phone"></td>
    <td width="33%"><img src="docs/screenshots/phone-details.webp" alt="A series on a phone, with seasons, episodes and download buttons"></td>
    <td width="33%"><img src="docs/screenshots/phone-home-ar.webp" alt="Home on a phone in Arabic, right to left"></td>
  </tr>
  <tr>
    <td align="center">Home</td>
    <td align="center">A series</td>
    <td align="center">In Arabic</td>
  </tr>
</table>

### Desktop

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/desktop-home.webp" alt="Home on the desktop, with the top bar"></td>
    <td width="50%"><img src="docs/screenshots/desktop-player.webp" alt="The desktop player, paused, with Arabic subtitles and subtitle, quality and speed chips"></td>
  </tr>
  <tr>
    <td align="center">Home</td>
    <td align="center">Player</td>
  </tr>
</table>

### Android TV

<table>
  <tr>
    <td width="33%"><img src="docs/screenshots/tv-home.webp" alt="Home on Android TV, with tabs across the top"></td>
    <td width="33%"><img src="docs/screenshots/tv-details.webp" alt="A series on Android TV, with seasons, episodes and download buttons"></td>
    <td width="33%"><img src="docs/screenshots/tv-player.webp" alt="The TV player with its controls, driven by the remote"></td>
  </tr>
  <tr>
    <td align="center">Home</td>
    <td align="center">A series</td>
    <td align="center">Player</td>
  </tr>
</table>

## Keyboard shortcuts

These work in the player on Windows and Linux. You can also click the video to play or pause, and use the mouse wheel for volume.

<details>
<summary>Show all shortcuts</summary>

| Key | Action |
|---|---|
| Space or K | Play or pause |
| ← / → | Back or forward 10 seconds |
| Shift + ← / → | Back or forward 60 seconds |
| ↑ / ↓ | Volume up or down |
| 0–9 | Jump to 0–90% of the video |
| F or double-click | Full screen |
| M | Mute |
| C | Next subtitle choice |
| S | Skip intro |
| N | Next episode |
| [ / ] | Slower or faster |
| Esc | Leave full screen, close a menu, or leave the player |
</details>

## Good to know

- **It's unofficial.** Cinemakom is an independent app, not affiliated with or endorsed by Shabakaty or Cinemana. It has no server of its own: everything comes straight from Cinemana.
- **Your library stays on your device.** There's no login, so your history and favorites don't sync with the Cinemana website or between devices.
- **No tracking.** It never contacts Cinemana's tracking or ad servers. If Cinemana stops answering, it checks the public status page to tell you why. Once a day it asks cinemakom.com whether a newer version is out, sending nothing about you; you can turn that off in Settings → Help.
- **No ratings.** You won't see scores, age ratings, likes or "Top rated" lists.
- **No censorship.** Nothing is hidden, blurred or skipped, and there are no parental controls.

## Help

**Nothing loads?** Check that you're on Earthlink and turn off any VPN.

**Found a bug?** In the app, go to **Settings → Help → Report a bug**. It fills in your app version and device, and you can send it by email or on GitHub. You can also [open an issue](https://github.com/sharon-xa/cinemakom/issues) here. If it happened with a video, say which title.

## For developers

Cinemakom is built with Flutter. [CONTRIBUTING.md](CONTRIBUTING.md) covers building it, running the tests, how the code is organised and how to send a change.

## Licence

[MIT](LICENSE). The bundled fonts are under the SIL Open Font License ([their licences](assets/fonts/licenses)). Posters, artwork and videos in the app and the screenshots belong to their owners and come from Cinemana.
