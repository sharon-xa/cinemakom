#!/usr/bin/env python3
"""An update from a published release keeps the user's data (Windows, Linux).

    python tool/update_test.py --from v2.0.0 --to <setup.exe | AppImage>
        --expect 3.0.0 [--shots <folder>]

1. The published release is downloaded (its SHA-256 checked), installed and
   opened, so it makes its own settings and library.
2. A library is written into it: history, a favorite, a hidden title, a
   finished download with its video and subtitle, and a paused one. It opens
   once more with them, and what it leaves is what the update must keep.
3. The new version is installed over it and opened twice. Every row, setting
   and file must be the same, the version the new one, the library upgraded,
   and the log free of errors.

Windows: uses the real app folders and installs for this user, so it refuses
to start where Cinemakom is or was installed: it's for CI and clean PCs
(Windows Sandbox). It uninstalls at the end and deletes what it made.
Linux: everything is in a temporary HOME; it needs a Wayland display.
"""

import argparse
import hashlib
import json
import os
import shutil
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

REPO = "https://github.com/sharon-xa/cinemakom/releases/download"
WINDOWS = sys.platform == "win32"
T = 1795089600  # 2026-11-19, seconds (drift's dates)
VIDEO = b"not a real video " * 4096
SUBTITLE = "1\n00:00:01,000 --> 00:00:02,000\nمرحبا\n".encode()


class Failed(Exception):
    pass


def check(ok, what):
    print(("  ok    " if ok else "  FAIL  ") + what, flush=True)
    if not ok:
        raise Failed(what)


def fetch(url, to):
    with urllib.request.urlopen(url, timeout=120) as r, open(to, "wb") as f:
        shutil.copyfileobj(r, f)


def published(tag, folder):
    """The installer or AppImage of release [tag], its checksum checked."""
    kind = "windows-x64-setup.exe" if WINDOWS else "linux-x64.AppImage"
    name = f"cinemakom-{tag}-{kind}"
    fetch(f"{REPO}/{tag}/{name}", folder / name)
    fetch(f"{REPO}/{tag}/SHA256SUMS.txt", folder / "sums.txt")
    sums = {}
    for line in (folder / "sums.txt").read_text().splitlines():
        digest, file = line.split(maxsplit=1)
        sums[file.lstrip("*")] = digest
    got = hashlib.sha256((folder / name).read_bytes()).hexdigest()
    check(got == sums.get(name), f"{name} downloaded, its checksum right")
    return folder / name


class WindowsApp:
    def __init__(self, work):
        local = Path(os.environ["LOCALAPPDATA"])
        names = ("io.github.sharon_xa", "Cinemakom")
        self.programs = local / "Programs" / "Cinemakom"
        self.data = local.joinpath(*names)
        self.state = self.data
        self.roaming = Path(os.environ["APPDATA"]).joinpath(*names)
        self.videos = Path(os.environ["USERPROFILE"]) / "Videos" / "Cinemakom"
        self.settings = self.roaming / "shared_preferences.json"
        for there in (self.programs, self.data, self.roaming, self.videos):
            if there.exists():
                raise SystemExit(f"Refusing to run: {there} exists, and this "
                                 "test would change a real Cinemakom.")

    def install(self, setup):
        subprocess.run([str(setup), "/VERYSILENT", "/NORESTART",
                        "/SUPPRESSMSGBOXES"], check=True, timeout=300)

    def start(self):
        return subprocess.Popen([str(self.programs / "cinemakom.exe")])

    def close(self, app):
        # WM_CLOSE to its window, as the user's X
        subprocess.run(["taskkill", "/PID", str(app.pid)], check=False,
                       stdout=subprocess.DEVNULL)

    def shot(self, to):
        script = (
            "Add-Type -AssemblyName System.Windows.Forms,System.Drawing;"
            "$b=[Windows.Forms.SystemInformation]::VirtualScreen;"
            "$i=New-Object Drawing.Bitmap $b.Width,$b.Height;"
            "$g=[Drawing.Graphics]::FromImage($i);"
            "$g.CopyFromScreen($b.Location,[Drawing.Point]::Empty,$b.Size);"
            f"$i.Save('{to}')")
        subprocess.run(["powershell", "-NoProfile", "-Command", script],
                       check=False)

    def clean(self):
        uninstaller = self.programs / "unins000.exe"
        if uninstaller.exists():
            subprocess.run([str(uninstaller), "/VERYSILENT", "/NORESTART",
                            "/SUPPRESSMSGBOXES"], check=False, timeout=300)
            # It removes its own folder a moment later; a next run needs it gone
            for _ in range(30):
                if not self.programs.exists():
                    break
                time.sleep(1)
        # All made by this test: none of it was there when it started
        for made in (self.data, self.roaming, self.videos):
            shutil.rmtree(made, ignore_errors=True)


class LinuxApp:
    def __init__(self, work):
        app_id = "io.github.sharon_xa.cinemakom"
        home = work / "home"
        self.env = {k: v for k, v in os.environ.items()
                    if not k.startswith("XDG_") or k == "XDG_RUNTIME_DIR"}
        self.env |= {"HOME": str(home), "APPIMAGE_EXTRACT_AND_RUN": "1"}
        self.data = home / ".local/share" / app_id
        self.state = home / ".local/state" / app_id
        self.videos = home / "Videos" / "Cinemakom"
        self.settings = self.data / "shared_preferences.json"
        self.appimage = home / "cinemakom.AppImage"
        home.mkdir()

    def install(self, appimage):
        shutil.copy(appimage, self.appimage)
        self.appimage.chmod(0o755)

    def start(self):
        # A session bus of its own: one Cinemakom runs per session, so on the
        # user's this would bring theirs to the front instead
        return subprocess.Popen(["dbus-run-session", "--", str(self.appimage)],
                                env=self.env,
                                start_new_session=True,
                                stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL)

    def close(self, app):
        os.killpg(app.pid, signal.SIGTERM)

    def shot(self, to):
        subprocess.run(["grim", str(to)], check=False)

    def clean(self):
        pass  # the temporary folder goes


def session(app, seconds, shot=None):
    """Opens the app for [seconds]; its log."""
    running = app.start()
    time.sleep(seconds)
    check(running.poll() is None, f"it's still open after {seconds} s")
    if shot:
        app.shot(shot)
    app.close(running)
    try:
        running.wait(20)
    except subprocess.TimeoutExpired:
        raise Failed("it didn't close within 20 s")
    time.sleep(2)  # Windows lets go of the files a moment later
    log = next(iter(app.state.rglob("current.log")), None)
    check(log is not None, "it wrote its log")
    return log.read_text(encoding="utf-8", errors="replace")


def insert(db, table, row):
    names = ", ".join(row)
    db.execute(f"INSERT INTO {table} ({names}) VALUES "
               f"({', '.join('?' * len(row))})", list(row.values()))


def seed(app):
    """Writes a library into the installed release."""
    folder = app.videos / "Update test (1994)"
    folder.mkdir(parents=True)
    video, subtitle = "Update test S01E01 720p.mp4", "Update test S01E01 720p.ar.srt"
    (folder / video).write_bytes(VIDEO)
    (folder / subtitle).write_bytes(SUBTITLE)
    db = sqlite3.connect(app.data / "cinemakom.sqlite")
    insert(db, "watch_history", dict(
        video_id="990000002", series_id="990000001", season=1, episode=2,
        position_ms=60000, duration_ms=1320000, finished=0, updated_at=T,
        title_en="Update test", title_ar="تجربة التحديث", kind="series"))
    insert(db, "favorites", dict(
        title_id="990000001", title_en="Update test", title_ar="تجربة التحديث",
        kind="series", year=1994, genre_en="Comedy", genre_ar="كوميدي",
        added_at=T))
    insert(db, "continue_hidden", dict(title_id="990000009", hidden_at=T))
    common = dict(title_en="Update test", base_directory="root",
                  directory=str(folder), added_at=T, updated_at=T)
    insert(db, "downloads", common | dict(
        video_id="990000001", title_id="990000001", season=1, episode=1,
        kind="series", quality="720p", file_name=video,
        subtitles=json.dumps([{"lang": "ar", "file": subtitle, "format": "srt"}]),
        total_bytes=len(VIDEO), downloaded_bytes=len(VIDEO),
        status="complete", completed_at=T))
    insert(db, "downloads", common | dict(
        video_id="990000005", title_id="990000005", kind="movies",
        quality="1080p", file_name="Paused 1080p.mp4", total_bytes=3000000000,
        downloaded_bytes=1500000000, status="paused", paused_by_user=1))
    db.commit()
    db.close()


def library(app):
    """(schema, {table: rows}) as the app left it."""
    db = sqlite3.connect(app.data / "cinemakom.sqlite")
    db.row_factory = sqlite3.Row
    tables = {t: [dict(r) for r in db.execute(f"SELECT * FROM {t} ORDER BY 1")]
              for t in ("watch_history", "favorites", "continue_hidden",
                        "downloads")}
    version = db.execute("PRAGMA user_version").fetchone()[0]
    check(db.execute("PRAGMA integrity_check").fetchone()[0] == "ok",
          f"the library (schema {version}) is intact")
    db.close()
    return version, tables


def same(before, after):
    """Every row and value there was is still there; columns may be new."""
    for table, rows in before.items():
        check(len(rows) == len(after[table]), f"{table}: {len(rows)} rows kept")
        for old, new in zip(rows, after[table]):
            changed = {k: (v, new.get(k)) for k, v in old.items()
                       if k != "updated_at" and new.get(k) != v}
            check(not changed, f"{table} {next(iter(old.values()))}: "
                  + (f"changed {changed}" if changed else "unchanged"))


def errors(log):
    bad = ("error     ", "uncaught", "SqliteException", "can't read the saved")
    return [line for line in log.splitlines() if any(b in line for b in bad)]


def run(args, work):
    app = (WindowsApp if WINDOWS else LinuxApp)(work)
    shots = Path(args.shots).resolve() if args.shots else work
    shots.mkdir(parents=True, exist_ok=True)
    try:
        print(f"== {args.old}, as published", flush=True)
        app.install(published(args.old, work))
        app.settings.parent.mkdir(parents=True, exist_ok=True)
        app.settings.write_text('{"language":"ar","subtitleSize":"large"}')
        session(app, args.seconds)
        seed(app)
        log = session(app, args.seconds, shots / "before.png")
        check(f"Cinemakom {args.old.lstrip('v')} " in log,
              f"the log says {args.old}")
        old_schema, before = library(app)
        check(all(before.values()), "it kept the library written into it")

        print(f"== updated to {args.expect}", flush=True)
        app.install(args.new)
        for time_open in ("first", "second"):
            log = session(app, args.seconds, shots / f"after-{time_open}.png")
            (shots / f"after-{time_open}.log").write_text(log, encoding="utf-8")
            check(f"Cinemakom {args.expect} " in log,
                  f"{time_open} start: the log says {args.expect}")
            check(not errors(log), f"no errors in the log {errors(log)[:3]}")
            schema, after = library(app)
            check(schema >= old_schema, f"schema {old_schema} -> {schema}")
            same(before, after)
            kept = json.loads(app.settings.read_text(encoding="utf-8"))
            check((kept.get("language"), kept.get("subtitleSize"))
                  == ("ar", "large"), "the settings are kept")
            folder = app.videos / "Update test (1994)"
            check(sorted(f.read_bytes() for f in folder.iterdir())
                  == sorted([VIDEO, SUBTITLE]),
                  "the downloaded video and its subtitle are untouched")
        print("PASSED", flush=True)
    finally:
        app.clean()


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    parser.add_argument("--from", dest="old", required=True, metavar="TAG")
    parser.add_argument("--to", dest="new", required=True, type=Path)
    parser.add_argument("--expect", required=True, help="the new version")
    parser.add_argument("--seconds", type=int, default=15, help="each time open")
    parser.add_argument("--shots", help="keeps screenshots and logs here")
    args = parser.parse_args()
    args.new = args.new.resolve(strict=True)
    sys.stdout.reconfigure(encoding="utf-8")
    with tempfile.TemporaryDirectory(prefix="cinemakom-update-",
                                     ignore_cleanup_errors=True) as work:
        try:
            run(args, Path(work))
        except Failed as e:
            sys.exit(f"FAILED: {e}")


if __name__ == "__main__":
    main()
