#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/root/etc/default" "$tmp/root/etc/systemd/system" \
    "$tmp/root/etc/modules-load.d" "$tmp/root/usr/local/bin"
for folder in kernel sound backlight buttons mic net vdec rootfs logo plymouth; do
    ln -s "$repo/$folder" "$tmp/$folder"
done
printf '#!/bin/sh\necho 0\n' > "$tmp/bin/id"
chmod +x "$tmp/bin/id"
: > "$tmp/input.img"
sed '/^# --- 0\. U-Boot environment/,$d' "$repo/build_tsw_mainline.sh" > "$tmp/preflight"
printf 'printf "MAP_POWER_TO_F12=%%s\\n" "$MAP_POWER_TO_F12"\n' >> "$tmp/preflight"
preflight() {
    env -i PATH="$tmp/bin:$PATH" HOME="$tmp" WORK="$tmp/work" "$@" \
        bash "$tmp/preflight" "$tmp/input.img" "$tmp/output.img" 2>&1
}
[[ "$(preflight env)" == *"MAP_POWER_TO_F12=0"* ]]
[[ "$(preflight env MAP_POWER_TO_F12=)" == *"MAP_POWER_TO_F12=0"* ]]
[[ "$(preflight env MAP_POWER_TO_F12=0)" == *"MAP_POWER_TO_F12=0"* ]]
[[ "$(preflight env MAP_POWER_TO_F12=1)" == *"MAP_POWER_TO_F12=1"* ]]
if output=$(preflight env MAP_POWER_TO_F12=invalid); then
    echo "invalid MAP_POWER_TO_F12 was accepted" >&2
    exit 1
fi
[[ "$output" == *"MAP_POWER_TO_F12 must be 0 or 1"* ]]
printf 'MAP_POWER_TO_F12=1\n' > "$tmp/.env"
[[ "$(preflight env)" == *"MAP_POWER_TO_F12=1"* ]]

sed -n '/^# Side buttons: see buttons\//,/^# MAC:/{ /^# MAC:/d; p; }' \
    "$repo/build_tsw_mainline.sh" > "$tmp/install"
run_install() {
    ROOT="$tmp/root" BTN="$repo/buttons" MAP_POWER_TO_F12="$1" bash -e "$tmp/install"
}
run_install 0
grep -qx 'KEYS=POWER F13 F14 F15 F16' "$tmp/root/etc/default/tsw-buttons"
cp "$tmp/root/etc/default/tsw-buttons" "$tmp/default-config"
run_install 1
grep -qx 'KEYS=F12 F13 F14 F15 F16' "$tmp/root/etc/default/tsw-buttons"
PYTHONDONTWRITEBYTECODE=1 BUTTON_CONFIG_POWER="$tmp/default-config" BUTTON_CONFIG_F12="$tmp/root/etc/default/tsw-buttons" \
    python3 "$repo/buttons/test_tsw_buttons.py"
echo "Button build tests passed"
