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
dest="$HOME/.local/lib/cinemakom"
bin="$HOME/.local/bin/cinemakom"
desktop="$data_home/applications/$app_id.desktop"
icons="$data_home/icons/hicolor"

say() { printf '%s\n' "$*"; }
die() { printf 'cinemakom: %s\n' "$*" >&2; exit 1; }

# Not read from $0: piped into bash, there's no file.
usage() {
  cat <<'EOF'
Installs or updates Cinemakom for this user (no sudo):
  install.sh                       the latest release (again: updates it)
  install.sh --version v1.2.0      a given release
  install.sh --file <x.AppImage>   an AppImage already downloaded
  install.sh --force               installs again, even the same version
  install.sh --uninstall           removes the app; your library stays
EOF
}

# Removes whatever is there, so a damaged or half-removed install goes too.
# The command and the menu entry only if they're ours (they run $dest).
uninstall() {
  local found=false path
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
  $found || die "Cinemakom isn't installed (no $dest)."
  # By name, not from the app's own copy, which may be gone.
  if [[ -d "$icons" ]]; then
    find "$icons/" -path '*/apps/*' -name "$app_id.*" -delete
  fi
  refresh_menus
  say "Cinemakom is uninstalled."
  say "Your library, settings and downloads are still there. To remove them too:"
  say "  ${XDG_DATA_HOME:-~/.local/share}/$app_id     (library, settings)"
  say "  ${XDG_CACHE_HOME:-~/.cache}/$app_id     (posters)"
  say "  ${XDG_STATE_HOME:-~/.local/state}/$app_id     (activity log)"
  say "  your Videos folder's Cinemakom folder     (downloads)"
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
    curl -fL --connect-timeout 15 --speed-limit 1 --speed-time 30 "$@" || code=$?
    case $code in 0 | 22 | 23) return "$code" ;; esac
    [[ $try == 5 ]] && break
    say "Connection problem. Trying again…" >&2
    sleep 2
  done
  return "$code"
}

latest_tag() {
  # /releases/latest redirects to /releases/tag/<tag>: no API, no token.
  local url
  url=$(fetch -sSI -o /dev/null -w '%{url_effective}' \
    "https://github.com/$repo/releases/latest") ||
    die "Couldn't reach GitHub. Check your connection and try again."
  [[ "$url" == */tag/* ]] || die "No release found at github.com/$repo."
  printf '%s' "${url##*/}"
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
  say "Cinemakom $2 needs a newer Linux: glibc $need, and this system has $have."
  say "Ubuntu 24.04, Debian 13, Fedora 40 and anything newer work."
  [[ -d "$dest" ]] && say "The Cinemakom you have is unchanged."
  die "not installed."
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
      --version) version="${2:?--version needs a tag, such as v1.2.0}"; shift 2 ;;
      --file) file="${2:?--file needs an AppImage}"; shift 2 ;;
      --force) force=true; shift ;;
      --uninstall) uninstall; return ;;
      -h|--help) usage; return ;;
      *) die "unknown option $1 (try --help)" ;;
    esac
  done

  [[ "$(uname -s)" == Linux ]] || die "this installs the Linux app."
  [[ "$(uname -m)" == x86_64 ]] || die "only x86_64 (64-bit PC) is supported."
  [[ "$(ldd --version 2>&1 || true)" != *musl* ]] ||
    die "this system uses musl (as Alpine does), and Cinemakom needs glibc."
  # With sudo it would go in root's home, or leave root's files in yours.
  # --uninstall may use it, to remove such an install.
  local sudo_user="${SUDO_USER:-${DOAS_USER:-root}}"
  [[ $EUID != 0 || "$sudo_user" == root ]] ||
    die "run this without sudo: it installs for $sudo_user only."
  [[ -n "$version" && -n "$file" ]] && die "use --version or --file, not both."

  mkdir -p "$cache_home"
  # In the cache, not /tmp: the AppImage runs to unpack itself, and /tmp is
  # mounted noexec on some systems. Global, so the EXIT trap still sees it.
  tmp=$(mktemp -d "$cache_home/cinemakom-install.XXXXXX")
  trap 'rm -rf "$tmp"' EXIT

  local appimage="$tmp/cinemakom.AppImage" label
  if [[ -n "$file" ]]; then
    [[ -f "$file" ]] || die "no such file: $file"
    cp "$file" "$appimage"
    label="$(basename "$file")"
  else
    command -v curl >/dev/null || die "curl is needed: install it, then run this again."
    [[ -n "$version" ]] || version=$(latest_tag)
    label="$version"
    if [[ -f "$dest/VERSION" && "$(cat "$dest/VERSION")" == "$version" ]] && ! $force; then
      say "Cinemakom $version is already installed (--force installs it again)."
      return
    fi
    local name="cinemakom-$version-linux-x64.AppImage"
    local base="https://github.com/$repo/releases/download/$version"
    say "Downloading Cinemakom $version…"
    local code=0
    fetch -C - --progress-bar -o "$appimage" "$base/$name" || code=$?
    case $code in
      0) ;;
      22) die "couldn't download $name (is $version a release with a Linux AppImage?)" ;;
      23) die "couldn't save the download. Is the disk full?" ;;
      *) die "couldn't download $name. Check your connection and try again." ;;
    esac
    fetch -sS -o "$tmp/SHA256SUMS.txt" "$base/SHA256SUMS.txt" ||
      die "couldn't download the release's SHA256SUMS.txt"
    local want
    want=$(awk -v n="$name" '$2 == n || $2 == "*" n { print $1 }' "$tmp/SHA256SUMS.txt")
    [[ -n "$want" ]] || die "$name isn't in the release's SHA256SUMS.txt"
    [[ "$(sha256sum "$appimage" | cut -d' ' -f1)" == "$want" ]] ||
      die "the download is damaged (its checksum doesn't match). Try again."
  fi

  say "Installing…"
  chmod +x "$appimage"
  (cd "$tmp" && ./cinemakom.AppImage --appimage-extract >/dev/null) ||
    die "couldn't unpack the AppImage"
  [[ -x "$tmp/squashfs-root/AppRun" ]] || die "that file isn't a Cinemakom AppImage"
  check_system "$tmp/squashfs-root" "$label"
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

  say "Cinemakom $label is installed. Open it from your applications menu."
  if [[ "$command" == "$bin" && ":$PATH:" == *":$HOME/.local/bin:"* ]]; then
    command=cinemakom
  fi
  say "Or run: $command"
  [[ "$command" != "$dest/AppRun" ]] ||
    say "($bin was there already and isn't this app's, so it was left alone.)"
  if $running; then
    say "Cinemakom is open: close it and open it again to use this version."
  fi
  say "To update later, run this again."
  if $older; then
    say ""
    say "Warning: this version ($now) is older than the one you had ($had)."
    say "It may not work with your library, and updating again may not either."
    say "Before you open it, copy this folder somewhere safe:"
    say "  $data_home/$app_id"
  fi
}

main "$@"
