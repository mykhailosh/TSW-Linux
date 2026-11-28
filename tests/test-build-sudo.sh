#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/root/etc/sudoers.d"
for folder in kernel sound backlight buttons mic net vdec rootfs logo plymouth; do
    ln -s "$repo/$folder" "$tmp/$folder"
done
printf '#!/bin/sh\necho 0\n' > "$tmp/bin/id"
chmod +x "$tmp/bin/id"
: > "$tmp/input.img"
sed '/^# --- 0\. U-Boot environment/,$d' "$repo/build_tsw_mainline.sh" > "$tmp/preflight"
printf 'printf "SUDO_NOPASSWD=%%s\\n" "$SUDO_NOPASSWD"\n' >> "$tmp/preflight"

preflight() {
    env -i PATH="$tmp/bin:$PATH" HOME="$tmp" WORK="$tmp/work" "$@" \
        bash "$tmp/preflight" "$tmp/input.img" "$tmp/output.img" 2>&1
}
[[ "$(preflight env)" == *"SUDO_NOPASSWD=1"* ]]
[[ "$(preflight env SUDO_NOPASSWD=)" == *"SUDO_NOPASSWD=1"* ]]
[[ "$(preflight env SUDO_NOPASSWD=0)" == *"SUDO_NOPASSWD=0"* ]]
[[ "$(preflight env SUDO_NOPASSWD=1)" == *"SUDO_NOPASSWD=1"* ]]
if output=$(preflight env SUDO_NOPASSWD=invalid); then
    echo "invalid SUDO_NOPASSWD was accepted" >&2
    exit 1
fi
[[ "$output" == *"SUDO_NOPASSWD must be 0 or 1"* ]]

cat > "$tmp/install" <<'EOF'
set -euo pipefail
chroot() {
    [ "$2" = /usr/sbin/visudo ] && [ "$3" = -c ]
    visudo -c -f "$ROOT/etc/sudoers.d/90-tsw-sudo"
}
EOF
sed -n '/^# Optionally allow members of the sudo group/,/^# Public-key SSH login/{ /^# Public-key SSH login/d; p; }' \
    "$repo/build_tsw_mainline.sh" >> "$tmp/install"
ROOT="$tmp/root" SUDO_NOPASSWD=0 bash "$tmp/install"
[ ! -e "$tmp/root/etc/sudoers.d/90-tsw-sudo" ]
ROOT="$tmp/root" SUDO_NOPASSWD=1 bash "$tmp/install"
grep -qx '%sudo ALL=(ALL:ALL) NOPASSWD: ALL' "$tmp/root/etc/sudoers.d/90-tsw-sudo"
[ "$(stat -c %a "$tmp/root/etc/sudoers.d/90-tsw-sudo")" = 440 ]
echo "Sudo build tests passed"
