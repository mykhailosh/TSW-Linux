#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/root/home/image-user"
for folder in kernel sound backlight buttons mic net vdec rootfs logo plymouth; do
    ln -s "$repo/$folder" "$tmp/$folder"
done
printf '#!/bin/sh\necho 0\n' > "$tmp/bin/id"
chmod +x "$tmp/bin/id"
: > "$tmp/input.img"
ssh-keygen -q -t ed25519 -N '' -f "$tmp/key"
cat "$tmp/key.pub" "$tmp/key.pub" > "$tmp/multiple.pub"

sed '/^# --- 0\. U-Boot environment/,$d' "$repo/build_tsw_mainline.sh" > "$tmp/preflight"
printf 'echo "preflight passed"\n' >> "$tmp/preflight"
preflight() {
    env -i PATH="$tmp/bin:$PATH" HOME="$tmp" WORK="$tmp/work" SSH_PUBLIC_KEY="$1" \
        bash "$tmp/preflight" "$tmp/input.img" "$tmp/output.img" 2>&1
}

for key in '' "$tmp/key.pub"; do
    output=$(preflight "$key")
    [[ "$output" == *"preflight passed"* ]]
done
for key in "$tmp/missing" "$tmp/key" "$tmp/multiple.pub"; do
    if preflight "$key" > /dev/null; then
        echo "invalid SSH key was accepted" >&2
        exit 1
    fi
done

cat > "$tmp/install" <<'EOF'
set -euo pipefail
chroot() {
    case "$2 $3" in
        'id -u') id -u ;;
        'id -g') id -g ;;
        'getent passwd') printf 'image-user:x:1:1::/home/image-user:/bin/bash\n' ;;
        *) return 1 ;;
    esac
}
die() { echo "$*" >&2; exit 1; }
EOF
sed -n '/^# Public-key SSH login/,/^# Sound settings:/{ /^# Sound settings:/d; p; }' \
    "$repo/build_tsw_mainline.sh" >> "$tmp/install"
run_install() {
    ROOT="$tmp/root" USER_NAME=image-user SSH_PUBLIC_KEY="$1" bash "$tmp/install"
}

run_install ''
[ ! -e "$tmp/root/home/image-user/.ssh" ]
grep -qx 'PubkeyAuthentication yes' "$tmp/root/etc/ssh/sshd_config.d/00-tsw-pubkey.conf"
run_install "$tmp/key.pub"
cmp "$tmp/key.pub" "$tmp/root/home/image-user/.ssh/authorized_keys"
[ "$(stat -c %a "$tmp/root/home/image-user/.ssh")" = 700 ]
[ "$(stat -c %a "$tmp/root/home/image-user/.ssh/authorized_keys")" = 600 ]
[ "$(stat -c %u:%g "$tmp/root/home/image-user/.ssh/authorized_keys")" = "$(id -u):$(id -g)" ]
echo "SSH provisioning tests passed"
