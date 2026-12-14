#!/usr/bin/env bash
# Installs Cinemakom on Linux, for this user only (no sudo), or updates it:
#
#   curl -fsSL https://github.com/sharon-xa/cinemakom/releases/latest/download/install.sh | bash
#
#   install.sh                       # the latest release (again: updates it)
#   install.sh --version v1.2.0      # a given release
#   install.sh --file <x.AppImage>   # an AppImage already downloaded
#   install.sh --uninstall           # removes the app; your library stays
#
# It downloads the release's AppImage, checks it against the release's
# SHA256SUMS.txt, and unpacks it into ~/.local/lib/cinemakom, so it runs
# without FUSE. Then it adds `cinemakom` to ~/.local/bin and Cinemakom to
# the applications menu. docs/PACKAGING.md §3.
set -euo pipefail

repo=sharon-xa/cinemakom
app_id=io.github.sharon_xa.cinemakom
data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
[[ "$data_home" = /* ]] || data_home="$HOME/.local/share"
cache_home="${XDG_CACHE_HOME:-$HOME/.cache}"
[[ "$cache_home" = /* ]] || cache_home="$HOME/.cache"
state_home="${XDG_STATE_HOME:-$HOME/.local/state}"
[[ "$state_home" = /* ]] || state_home="$HOME/.local/state"
dest="$HOME/.local/lib/cinemakom"
bin="$HOME/.local/bin/cinemakom"
desktop="$data_home/applications/$app_id.desktop"
icons="$data_home/icons/hicolor"

# --- What it looks like. Colours, the progress bar and lines that change only
# on a terminal; plain lines in a file or a pipe, or with NO_COLOR.
fancy=false
[[ -t 1 && -t 2 && "${TERM:-dumb}" != dumb && -z "${NO_COLOR:-}" ]] && fancy=true
bold="" dim="" red="" green="" amber="" off=""
if $fancy; then
  bold=$'\e[1m' dim=$'\e[2m' red=$'\e[31m' green=$'\e[32m' off=$'\e[0m'
  # The app's own amber (MarqueeColors.bulb), or the nearest there is.
  case "${COLORTERM:-} $TERM" in
    *truecolor* | *24bit*) amber=$'\e[38;2;244;183;64m' ;;
    *256color*) amber=$'\e[38;5;214m' ;;
    *) amber=$'\e[33m' ;;
  esac
fi
tick="+" cross="x" bulb="*" bar_on="=" bar_off="-"
case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}} ${TERM:-}" in
  *" linux") ;;   # the text console's font has few symbols
  *[Uu][Tt][Ff]8* | *[Uu][Tt][Ff]-8*)
    tick="✓" cross="✗" bulb="●" bar_on="━" bar_off="─" ;;
esac

tmp="" bar_pid="" line_open=false

say() { printf '  %s\n' "$*"; }

# The step being done: a line its `ok` (or an error) then takes over.
step() {
  if $fancy; then
    printf '\r\e[K  %s%s%s %s' "$amber" "$bulb" "$off" "$*"
    line_open=true
  else
    say "$*"
  fi
}

clear_line() {
  if $line_open; then printf '\r\e[K'; fi
  line_open=false
}

ok() { clear_line; say "$green$tick$off $*"; }

# die <what went wrong> [<what to do>…]
die() {
  stop_bar
  {
    clear_line
    if $fancy; then say "$red$cross$off $1"; else printf 'cinemakom: %s\n' "$1"; fi
    shift
    for hint in "$@"; do say "  $hint"; done
    if $fancy; then echo; fi
  } >&2
  exit 1
}

# However it ends, Ctrl+C included.
cleanup() {
  stop_bar
  if $line_open; then echo; fi
  [[ -z "$tmp" ]] || rm -rf "$tmp"
}
trap cleanup EXIT

# The name in lights, as on a cinema's marquee.
header() {
  $fancy || return 0
  local lights="" i
  for i in 1 2 3 4 5 6; do lights+="$amber$bulb $dim$bulb$off "; done
  printf '\n  %s\n     %sC I N E M A K O M%s\n  %s\n\n' "$lights" "$bold" "$off" "$lights"
}

# A path as people write it: ~/… for the home folder.
short() { if [[ "$1" == "$HOME"/* ]]; then printf '~%s' "${1#"$HOME"}"; else printf '%s' "$1"; fi; }

mb() { printf '%d.%d' $(($1 / 1000000)) $(($1 / 100000 % 10)); }

# Draws how much of file $1 is there, of $2 bytes (0: unknown), until stopped.
# The bar is what runs in the background, not the download, so Ctrl+C stops
# the download as usual.
start_bar() {
  $fancy || return 0
  local file="$1" total="$2" cols width
  cols=$(stty size 2>/dev/null </dev/tty | cut -d' ' -f2) || true
  [[ "$cols" =~ ^[1-9][0-9]*$ ]] || cols=80
  width=$((cols - 46))
  if ((width > 28)); then width=28; fi
  printf '\e[?25l'   # no cursor while it moves
  line_open=true
  (
    while [[ -d "$tmp" ]]; do
      size=$(stat -c %s "$file" 2>/dev/null) || size=0
      if ((total > 0 && width >= 4)); then
        n=$((size * width / total))
        printf -v full '%*s' "$n" ""
        printf -v rest '%*s' $((width - n)) ""
        printf '\r\e[K  %s%s%s Downloading  %s%s%s%s%s%s %3d%%  %s%s of %s MB%s' \
          "$amber" "$bulb" "$off" "$amber" "${full// /$bar_on}" "$off" \
          "$dim" "${rest// /$bar_off}" "$off" $((size * 100 / total)) \
          "$dim" "$(mb "$size")" "$(mb "$total")" "$off"
      else
        printf '\r\e[K  %s%s%s Downloading  %s MB' "$amber" "$bulb" "$off" "$(mb "$size")"
      fi
      sleep 0.15
    done
  ) &
  bar_pid=$!
}

stop_bar() {
  [[ -n "$bar_pid" ]] || return 0
  kill "$bar_pid" 2>/dev/null || true
  wait "$bar_pid" 2>/dev/null || true
  bar_pid=""
  printf '\e[?25h'
}

# --- What it does.

# Not read from $0: piped into bash, there's no file.
usage() {
  cat <<'EOF'
Installs or updates Cinemakom, for you only (no sudo).

  install.sh                       the latest version (again: updates it)
  install.sh --version v1.2.0      a given version
  install.sh --file <x.AppImage>   an AppImage you already downloaded
  install.sh --force               installs again, even the same version
  install.sh --uninstall           removes the app; your library stays
EOF
}

# Removes whatever is there, so a damaged or half-removed install goes too.
# The command and the menu entry only if they're ours (they run $dest).
uninstall() {
  local found=false path
  header
  if [[ "$(readlink "$bin" 2>/dev/null)" == "$dest/"* ]]; then
    found=true
    rm -f "$bin"
  fi
  if grep -qsF "${dest//\\/\\\\}/AppRun" "$desktop"; then
    found=true
    rm -f "$desktop"
  fi
  # .new and .old: an update that was cut off.
  for path in "$dest" "$dest.new" "$dest.old"; do
    [[ -d "$path" ]] || continue
    found=true
    rm -rf "$path"
  done
  $found || die "Cinemakom isn't installed." "Looked in $(short "$dest")."
  # By name, not from the app's own copy, which may be gone.
  if [[ -d "$icons" ]]; then
    find "$icons/" -path '*/apps/*' -name "$app_id.*" -delete
  fi
  refresh_menus
  ok "Cinemakom is uninstalled"
  echo
  say "Your library, settings and downloads are still here."
  say "To remove them too, delete:"
  echo
  say "  $(short "$data_home/$app_id")  ${dim}library, settings$off"
  say "  $(short "$cache_home/$app_id")  ${dim}posters$off"
  say "  $(short "$state_home/$app_id")  ${dim}activity log$off"
  say "  the Cinemakom folder in your Videos folder  ${dim}downloads$off"
  echo
}

refresh_menus() {
  command -v update-desktop-database >/dev/null &&
    update-desktop-database -q "$data_home/applications" 2>/dev/null || true
  command -v gtk-update-icon-cache >/dev/null && [[ -f "$icons/index.theme" ]] &&
    gtk-update-icon-cache -q -t "$icons" 2>/dev/null || true
}

# curl, trying again when the connection fails or stalls for 30 s. With
# `-C -` a download continues from the bytes it has. An answer such as "not
# found" (22) or a full disk (23) is final.
fetch() {
  local try code
  for try in 1 2 3 4 5; do
    code=0
    curl -sfL --connect-timeout 15 --speed-limit 1 --speed-time 30 "$@" || code=$?
    case $code in 0 | 22 | 23) return "$code" ;; esac
    [[ $try == 5 ]] && break
    if $fancy; then printf '\r\e[K' >&2; fi
    say "$dim${bulb}$off Connection problem, trying again ($((try + 1)) of 5)" >&2
    sleep 2
  done
  return "$code"
}

latest_tag() {
  # /releases/latest redirects to /releases/tag/<tag>: no API, no token.
  local url
  url=$(fetch -I -o /dev/null -w '%{url_effective}' \
    "https://github.com/$repo/releases/latest") ||
    die "Couldn't reach GitHub." "Check your internet connection, then run this again."
  [[ "$url" == */tag/* ]] || die "No version of Cinemakom found on GitHub." \
    "See https://github.com/$repo/releases"
  printf '%s' "${url##*/}"
}

# Downloads $1 to $2, with a progress bar.
download() {
  local total code=0
  total=$(fetch -I "$1" | tr -d '\r' |
    awk 'tolower($1) == "content-length:" { n = $2 } END { print n + 0 }') || return
  start_bar "$2" "$total"
  fetch -C - -o "$2" "$1" || code=$?
  stop_bar
  return "$code"
}

# The C library is the system's own, and an app built for a newer one doesn't
# start. Stops before the old version, which still works, is replaced.
check_system() {
  local have need
  have=$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{ print $2 }') || true
  [[ -n "$have" ]] || return 0
  need=$(find "$1/usr" -type f -exec grep -aohE 'GLIBC_2\.[0-9]+' {} + |
    sed 's/^GLIBC_//' | sort -uV | tail -n 1) || true
  [[ -n "$need" ]] || return 0
  [[ "$(printf '%s\n' "$need" "$have" | sort -V | tail -n 1)" == "$have" ]] && return 0
  local kept=""
  [[ -d "$dest" ]] && kept="The Cinemakom you have is unchanged."
  die "Cinemakom $2 needs a newer Linux than this one." \
    "It works on Ubuntu 24.04, Debian 13, Fedora 40, and anything newer." \
    "(It needs glibc $need. This system has $have.)" ${kept:+"$kept"}
}

# The version of the app unpacked in $1, such as 3.0.0; nothing if unknown.
app_version() {
  sed -n 's/.*"version": *"\([0-9][0-9.]*\).*/\1/p' \
    "$1/usr/lib/cinemakom/data/flutter_assets/version.json" 2>/dev/null || true
}

# $1 as the program of a menu entry's Exec= line: quoted when it has a space
# or a special character, as the Desktop Entry spec says. With a % it starts
# through env: GLib looks for the program before it turns %% back into %.
desktop_exec() {
  local path="$1" char env=""
  [[ "$path" != *%* ]] || env="env "
  if [[ ! "$path" =~ ^[A-Za-z0-9/._+-]+$ ]]; then
    path="${path//\\/\\\\\\\\}"
    for char in '"' '`' '$'; do
      path="${path//"$char"/"\\\\$char"}"
    done
    path="\"${path//%/%%}\""
  fi
  printf '%s' "$env$path"
}

# Whether the installed Cinemakom is open.
is_running() {
  local exe
  for exe in /proc/[0-9]*/exe; do
    [[ "$exe" -ef "$dest/usr/lib/cinemakom/cinemakom" ]] && return 0
  done
  return 1
}

main() {
  local version="" file="" force=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --version) [[ -n "${2:-}" ]] || die "--version needs a version, such as v1.2.0."
        version="v${2#v}"; shift 2 ;;
      --file) [[ -n "${2:-}" ]] || die "--file needs an AppImage."
        file="$2"; shift 2 ;;
      --force) force=true; shift ;;
      --uninstall) uninstall; return ;;
      -h|--help) usage; return ;;
      *) die "There is no option $1." "See them all with --help." ;;
    esac
  done

  [[ "$(uname -s)" == Linux ]] || die "This is the Linux installer." \
    "For other devices: https://cinemakom.sharon-xa.com/en/"
  [[ "$(uname -m)" == x86_64 ]] || die "Cinemakom needs a 64-bit PC (x86_64)." "This one is $(uname -m)."
  [[ "$(ldd --version 2>&1 || true)" != *musl* ]] ||
    die "Cinemakom doesn't work on this Linux." \
      "It needs glibc, and this system uses musl, as Alpine does."
  # With sudo it would go in root's home, or leave root's files in yours.
  # --uninstall may use it, to remove such an install.
  local sudo_user="${SUDO_USER:-${DOAS_USER:-root}}"
  [[ $EUID != 0 || "$sudo_user" == root ]] ||
    die "Run this without sudo." \
    "Cinemakom installs for you only ($sudo_user), so it doesn't need it."
  [[ -n "$version" && -n "$file" ]] && die "Use --version or --file, not both."
  header

  mkdir -p "$cache_home"
  # In the cache, not /tmp: the AppImage runs to unpack itself, and /tmp is
  # mounted noexec on some systems. Global, so cleanup sees it.
  tmp=$(mktemp -d "$cache_home/cinemakom-install.XXXXXX")

  local appimage="$tmp/cinemakom.AppImage" label shown
  if [[ -n "$file" ]]; then
    [[ -f "$file" ]] || die "There is no file $file"
    cp "$file" "$appimage"
    label="$(basename "$file")"
    # Our builds' names have the version: cinemakom-v3.0.0-linux-x64.AppImage.
    shown="${label#cinemakom-v}"
    shown="${shown%-linux-x64.AppImage}"
  else
    command -v curl >/dev/null || die "This needs curl." "Install it, then run this again."
    local which=""
    if [[ -z "$version" ]]; then
      which="the latest version, "
      step "Looking for the latest version"
      # It has said what's wrong, over the line above.
      version=$(latest_tag) || { line_open=false; exit 1; }
    fi
    label="$version"
    shown="${version#v}"
    if [[ -f "$dest/VERSION" && "$(cat "$dest/VERSION")" == "$version" ]] && ! $force; then
      ok "You already have ${which}Cinemakom $shown"
      echo
      say "${dim}If something is wrong with it, --force installs it again.$off"
      echo
      return
    fi
    local name="cinemakom-$version-linux-x64.AppImage"
    local base="https://github.com/$repo/releases/download/$version"
    step "Downloading Cinemakom $shown"
    local code=0
    download "$base/$name" "$appimage" || code=$?
    case $code in
      0) ;;
      22) die "Couldn't find Cinemakom $shown for Linux." \
        "See which there are: https://github.com/$repo/releases" ;;
      23) die "Couldn't save the download." "Is the disk full?" ;;
      *) die "The download didn't finish." \
        "Check your internet connection, then run this again. (curl error $code)" ;;
    esac
    ok "Downloaded Cinemakom $shown $dim($(mb "$(stat -c %s "$appimage")") MB)$off"
    step "Checking the download"
    fetch -o "$tmp/SHA256SUMS.txt" "$base/SHA256SUMS.txt" ||
      die "Couldn't get the list to check the download against." \
        "Check your internet connection, then run this again."
    local want
    want=$(awk -v n="$name" '$2 == n || $2 == "*" n { print $1 }' "$tmp/SHA256SUMS.txt")
    [[ -n "$want" ]] || die "Couldn't check the download." \
      "$name isn't in the release's SHA256SUMS.txt."
    [[ "$(sha256sum "$appimage" | cut -d' ' -f1)" == "$want" ]] ||
      die "The download is damaged, so it wasn't installed." "Run this again."
    ok "Checked that it arrived whole"
  fi

  step "Installing"
  chmod +x "$appimage"
  (cd "$tmp" && ./cinemakom.AppImage --appimage-extract >/dev/null) ||
    die "Couldn't unpack the AppImage."
  [[ -x "$tmp/squashfs-root/AppRun" ]] || die "That file isn't a Cinemakom AppImage."
  check_system "$tmp/squashfs-root" "$shown"
  printf '%s\n' "$label" > "$tmp/squashfs-root/VERSION"

  # Going back to an older version? Said at the end, where it's seen.
  local had now older=false
  had=$(app_version "$dest")
  now=$(app_version "$tmp/squashfs-root")
  if [[ -n "$had" && -n "$now" && "$had" != "$now" ]] &&
    [[ "$(printf '%s\n' "$had" "$now" | sort -V | head -n 1)" == "$now" ]]; then
    older=true
  fi

  # Swap the old version out only once the new one is complete. An open
  # Cinemakom goes on, but what it hasn't loaded yet (libmpv, until the first
  # video) would be the new version's: the end says to reopen it.
  local running=false
  is_running && running=true
  mkdir -p "$(dirname "$dest")"
  rm -rf "$dest.new" "$dest.old"
  mv "$tmp/squashfs-root" "$dest.new"
  [[ -d "$dest" ]] && mv "$dest" "$dest.old"
  mv "$dest.new" "$dest"
  rm -rf "$dest.old"

  mkdir -p "$(dirname "$bin")" "$(dirname "$desktop")" "$icons"
  # A `cinemakom` command that isn't ours stays.
  local command="$bin"
  if [[ ( -e "$bin" || -L "$bin" ) && "$(readlink "$bin")" != "$dest/"* ]]; then
    command="$dest/AppRun"
  else
    ln -sfn "$dest/AppRun" "$bin"
  fi
  cp -r "$dest/usr/share/icons/hicolor/." "$icons/"
  # The menu entry runs the app by its full path: ~/.local/bin isn't on
  # every desktop's PATH.
  local line
  while IFS= read -r line; do
    case "$line" in
      Exec=*)
        printf 'Exec=%s\n' "$(desktop_exec "$dest/AppRun")"
        printf 'TryExec=%s\n' "${dest//\\/\\\\}/AppRun"
        ;;
      TryExec=*) ;;
      *) printf '%s\n' "$line" ;;
    esac
  done < "$dest/usr/share/applications/$app_id.desktop" > "$desktop"
  refresh_menus

  ok "Installed"
  echo
  if [[ -n "$had" && "$had" != "$now" ]] && ! $older; then
    say "${bold}Cinemakom is updated$off from $had to $shown."
  else
    say "${bold}Cinemakom $shown is ready.$off"
  fi
  echo
  if [[ "$command" == "$bin" && ":$PATH:" == *":$HOME/.local/bin:"* ]]; then
    command=cinemakom
  fi
  say "${dim}Open$off    from your applications menu, or run: $amber$(short "$command")$off"
  say "${dim}Update$off  by running this installer again"
  say "${dim}Remove$off  with --uninstall: https://github.com/$repo#linux"
  echo
  if [[ "$command" == "$dest/AppRun" ]]; then
    say "${amber}Note:$off $(short "$bin") was there already and isn't"
    say "this app's, so it was left alone."
    echo
  fi
  if $running; then
    say "${amber}Cinemakom is open.$off Close it and open it again to use this version."
    echo
  fi
  if $older; then
    say "${amber}Careful:$off this version ($now) is older than the one you had ($had)."
    say "It may not work with your library, and updating again may not either."
    say "Before you open it, copy this folder somewhere safe:"
    say "  $(short "$data_home/$app_id")"
    echo
  fi
}

main "$@"
