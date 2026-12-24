#!/usr/bin/env bash
# Checks the version codes of a release's APKs, read from the built files:
#   tool/check_version_codes.sh <apk> [apk...]
#
# Every APK of a release must have the same code, or Android refuses to
# switch from one to another (arm64 to 32-bit) as a downgrade, with "package
# appears to be invalid". And it must be above every code already released
# (3.1.1's x86_64 APK had 4018), or nobody can update without uninstalling,
# which deletes their library. android/app/build.gradle.kts sets the code.
set -euo pipefail

highest_old=4018

[[ $# -gt 0 ]] || { echo "Usage: $0 <apk> [apk...]" >&2; exit 2; }

sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}"
aapt2="$(find "$sdk/build-tools" -name aapt2 2>/dev/null | sort -V | tail -1)"
[[ -n "$aapt2" ]] || { echo "No aapt2 in $sdk/build-tools" >&2; exit 2; }

first=""
failed=0
for apk in "$@"; do
  badging="$("$aapt2" dump badging "$apk")"
  code="$(sed -n "s/^package:.* versionCode='\([0-9]*\)'.*/\1/p" <<<"$badging")"
  echo "${code:-?}  $(basename "$apk")"
  if [[ -z "$code" ]]; then
    echo "error: no version code in $apk" >&2
    failed=1
    continue
  fi
  first="${first:-$code}"
  if ((code <= highest_old)); then
    echo "error: $code isn't above $highest_old: people couldn't update" >&2
    failed=1
  fi
  if ((code != first)); then
    echo "error: $code differs from $first: every APK needs the same code" >&2
    failed=1
  fi
done
exit "$failed"
