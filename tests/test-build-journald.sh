#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/root"
sed -n '/^# Keep journal logs in RAM/,/^# Expand only the SD card/{ /^# Expand only the SD card/d; p; }' \
    "$repo/build_tsw_mainline.sh" > "$tmp/install"
ROOT="$tmp/root" bash -e "$tmp/install"

printf '[Journal]\nStorage=volatile\n' > "$tmp/expected"
cmp "$tmp/expected" "$tmp/root/etc/systemd/journald.conf.d/tsw-volatile.conf"
echo "Volatile journal build test passed"
