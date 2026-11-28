#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/work/rootfs"
for folder in kernel sound backlight buttons mic net vdec rootfs logo plymouth; do
    ln -s "$repo/$folder" "$tmp/$folder"
done
printf '#!/bin/sh\necho 0\n' > "$tmp/bin/id"
chmod +x "$tmp/bin/id"
: > "$tmp/input.img"
sed '/^# --- 0\. U-Boot environment/,$d' "$repo/build_tsw_mainline.sh" > "$tmp/build"
printf 'echo "preflight passed"\n' >> "$tmp/build"

run() {
    env -i PATH="$tmp/bin:$PATH" HOME="$tmp" WORK="$tmp/work" "$@" \
        bash "$tmp/build" "$tmp/input.img" "$tmp/output.img" 2>&1
}

if output=$(run env); then
    echo "existing rootfs was accepted" >&2
    exit 1
fi
[[ "$output" == *"$tmp/work/rootfs already exists"* ]]
[[ "$output" != *"preflight passed"* ]]

output=$(run env KERNEL_ONLY=1)
[[ "$output" == *"preflight passed"* ]]

rmdir "$tmp/work/rootfs"
output=$(run env)
[[ "$output" == *"preflight passed"* ]]

rm "$tmp/rootfs"
mkdir "$tmp/rootfs"
cp "$repo/rootfs/tsw-expand-root" "$tmp/rootfs/"
if output=$(run env); then
    echo "missing expansion service was accepted" >&2
    exit 1
fi
[[ "$output" == *"missing $tmp/rootfs/tsw-expand-root.service"* ]]
echo "Build preflight tests passed"
