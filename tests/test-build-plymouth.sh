#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/root"
for folder in kernel sound backlight buttons mic net vdec rootfs logo plymouth; do
    ln -s "$repo/$folder" "$tmp/$folder"
done
printf '#!/bin/sh\necho 0\n' > "$tmp/bin/id"
chmod +x "$tmp/bin/id"
: > "$tmp/input.img"
sed '/^# --- 0\. U-Boot environment/,$d' "$repo/build_tsw_mainline.sh" > "$tmp/preflight"
printf 'printf "USE_PLYMOUTH=%%s\\nPACKAGES=%%s\\nINITARGS=%%s\\n" "$USE_PLYMOUTH" "$CHROOT_PACKAGES" "$INITARGS"\n' >> "$tmp/preflight"
preflight() {
    env -i PATH="$tmp/bin:$PATH" HOME="$tmp" WORK="$tmp/work" "$@" \
        bash "$tmp/preflight" "$tmp/input.img" "$tmp/output.img" 2>&1
}

enabled=$(preflight env)
[[ "$enabled" == *"USE_PLYMOUTH=1"* ]]
[[ "$enabled" == *"PACKAGES=udev pulseaudio pulseaudio-utils libasound2-plugins plymouth"* ]]
[[ "$enabled" == *" quiet splash plymouth.ignore-serial-consoles logo.nologo systemd.show_status=false"* ]]
[[ "$enabled" != *"console=tty0"* && "$enabled" == *"console=ttyAML0,115200n8"* ]]
[[ "$(preflight env USE_PLYMOUTH=)" == *"USE_PLYMOUTH=1"* ]]
disabled=$(preflight env USE_PLYMOUTH=0)
[[ "$disabled" == *"USE_PLYMOUTH=0"* ]]
[[ "$disabled" == *"PACKAGES=udev pulseaudio pulseaudio-utils libasound2-plugins"$'\n'* ]]
[[ "$disabled" != *" splash"* && "$disabled" != *" quiet"* &&
   "$disabled" != *"plymouth.ignore-serial-consoles"* &&
   "$disabled" == *"console=tty0"* && "$disabled" == *"fbcon=nodefer"* ]]
if output=$(preflight env USE_PLYMOUTH=invalid); then
    echo "invalid USE_PLYMOUTH was accepted" >&2
    exit 1
fi
[[ "$output" == *"USE_PLYMOUTH must be 0 or 1"* ]]
[[ "$(preflight env KERNEL_ONLY=1 USE_PLYMOUTH=invalid)" == *"USE_PLYMOUTH=invalid"* ]]
rm "$tmp/logo"
mkdir "$tmp/logo"
if output=$(preflight env USE_PLYMOUTH=1); then
    echo "missing Plymouth bitmap was accepted" >&2
    exit 1
fi
[[ "$output" == *"logo/logo.bmp"* ]]
[[ "$(preflight env USE_PLYMOUTH=0)" == *"USE_PLYMOUTH=0"* ]]
rmdir "$tmp/logo"
ln -s "$repo/logo" "$tmp/logo"
printf 'USE_PLYMOUTH=0\n' > "$tmp/.env"
[[ "$(preflight env USE_PLYMOUTH=1)" == *"USE_PLYMOUTH=0"* ]]

sed -n '/^# Plymouth starts from the root filesystem/,/^# Optionally allow/{ /^# Optionally allow/d; p; }' \
    "$repo/build_tsw_mainline.sh" > "$tmp/install"
cat > "$tmp/bin/chroot" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$CHROOT_ARGS"
EOF
chmod +x "$tmp/bin/chroot"
export CHROOT_ARGS="$tmp/chroot-args"
PATH="$tmp/bin:$PATH" HERE="$repo" ROOT="$tmp/root" USE_PLYMOUTH=0 bash -e "$tmp/install"
[[ ! -e "$tmp/root/usr/share/plymouth/themes/tsw" && ! -e "$CHROOT_ARGS" ]]
PATH="$tmp/bin:$PATH" HERE="$repo" ROOT="$tmp/root" USE_PLYMOUTH=1 bash -e "$tmp/install"
theme="$tmp/root/usr/share/plymouth/themes/tsw"
cmp "$repo/plymouth/tsw.plymouth" "$theme/tsw.plymouth"
cmp "$repo/plymouth/tsw.script" "$theme/tsw.script"
printf '%s\n' "$tmp/root" /usr/sbin/plymouth-set-default-theme tsw > "$tmp/expected"
cmp "$tmp/expected" "$CHROOT_ARGS"
python3 - "$repo/logo/logo.bmp" "$theme/logo.png" <<'PY'
import sys
from PIL import Image, ImageChops

with Image.open(sys.argv[1]) as bmp, Image.open(sys.argv[2]) as png:
    assert png.format == "PNG"
    assert bmp.size == png.size
    assert ImageChops.difference(bmp.convert("RGB"), png.convert("RGB")).getbbox() is None
PY
echo "Plymouth build tests passed"
