#!/usr/bin/env bash
# Runs a Linux bundle on a network where Cinemana can be made silent, as on
# mobile data, while everything else works (docs/OFFLINE.md §6.2). Nothing on
# this PC changes: it's a network namespace (pasta, package passt), and the
# app's data goes to a temporary folder.
#
#   tool/no_cinemana.sh <bundle>/cinemakom
#
# What runs in it writes one word to the file $NET_CONTROL: "silent"
# (Cinemana's servers never answer), "nothing" (connected, but no server
# answers), "back", "none" (no network at all).
set -euo pipefail
if [ "${1:-}" != --inside ]; then
  exec pasta --config-net -- unshare -m bash "$0" --inside "$(realpath "$1")"
fi
dir=$(mktemp -d)
export NET_CONTROL=$dir/net
for v in DATA CACHE STATE CONFIG; do
  export "XDG_${v}_HOME=$dir/$v"
  mkdir -p "$dir/$v"
done
# The app is always process 13 or so in here, and media_kit's debug builds keep
# a pointer in a temp file named after it: one left by another run crashes it
export TMPDIR=$dir/tmp
mkdir -p "$TMPDIR"
# Names are looked up over this network, not by the PC's systemd-resolved,
# which a socket reaches from in here whatever the routes say
resolved=/run/systemd/resolve
if [ -f $resolved/resolv.conf ]; then
  cp $resolved/resolv.conf "$dir/resolv.conf"
  mount -t tmpfs tmpfs $resolved
  cp "$dir/resolv.conf" $resolved/resolv.conf
  cp "$dir/resolv.conf" $resolved/stub-resolv.conf
fi
ip link add quiet type dummy
ip link set quiet up
# Only IPv4 here: pasta's own IPv6 default would still count as a network
# after "none"
ip -6 route flush default
ip route save > "$dir/routes"
back() {
  ip route flush table main
  ip route restore < "$dir/routes"
}
(
  while sleep 0.2; do
    [ -s "$NET_CONTROL" ] || continue
    word=$(cat "$NET_CONTROL")
    rm "$NET_CONTROL"
    echo "network: $word"
    case $word in
      silent) back; ip route replace 46.151.64.0/24 dev quiet ;;
      # Not even the router, which looks the names up
      nothing) ip route flush table main; ip route add default dev quiet ;;
      none) ip route flush table main ;;
      back) back ;;
    esac
  done
) &
watch=$!
"$2" || true
kill $watch
rm -rf "$dir"
