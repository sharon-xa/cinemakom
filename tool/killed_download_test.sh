#!/usr/bin/env bash
# The app killed mid-download, then started again (docs/DOWNLOADS.md §13.12):
# runs integration_test/downloads_killed_test.dart twice on the same isolated
# app data, the first run killing itself at 40%.
#
#   tool/cdn_stand_in.py &
#   tool/killed_download_test.sh [ranges] [resumed]
#     ranges: 4 (default) or 1; resumed: paused and resumed before the kill
#
# Linux, and Windows in Git Bash (there the test itself moves the app's
# folders into $d: Windows has no XDG variables). About 64 MB from the
# stand-in, ~2 minutes.
set -u
ranges=${1:-4}
resumed=false
[ "${2:-}" = resumed ] && resumed=true
cd "$(dirname "$0")/.."
device=linux
d=$(mktemp -d)
case $(uname -s) in
  MINGW* | MSYS*)
    device=windows
    d=$(cygpath -m "$d") ;;  # C:/…, the form the app knows
esac
mkdir -p "$d/tmp" "$d/config"
printf 'XDG_VIDEOS_DIR="%s/videos"\nXDG_DOCUMENTS_DIR="%s/documents"\n' "$d" "$d" > "$d/config/user-dirs.dirs"
export XDG_DATA_HOME=$d/data XDG_CACHE_HOME=$d/cache XDG_STATE_HOME=$d/state \
  XDG_CONFIG_HOME=$d/config TMPDIR=$d/tmp
curl -s -m 3 http://127.0.0.1:8790/_reset > /dev/null ||
  { echo 'the stand-in is not running (tool/cdn_stand_in.py)'; exit 2; }
run() {
  fvm flutter test integration_test/downloads_killed_test.dart -d "$device" \
    --dart-define=CINEMAKOM_DOWNLOAD_RANGES="$ranges" \
    --dart-define=KILLED_AFTER_RESUME="$resumed" \
    --dart-define=KILLED_PHASE="$1" 2>&1 | grep -vE 'Gtk|Gdk|dbus'
}
echo "== start (ranges $ranges, resumed $resumed): killed at 40%"
run start
if [ ! -f "$XDG_DATA_HOME/killed-test/killed.json" ]; then
  echo 'FAILED: the first run never got to 40%'; exit 1
fi
echo "== continue"; ls -la "$XDG_DATA_HOME/killed-test/.partial" "$XDG_DATA_HOME/killed-test/Killed"
run continue | tee "$d/continue.log"
grep -q 'All tests passed' "$d/continue.log" || { echo FAILED; exit 1; }
rm -rf "$d"
echo PASSED
