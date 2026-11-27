#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

sed '/^\[ "$(id -u)" = 0 \]/,$d' "$repo/build_tsw_mainline.sh" > "$tmp/build"
cat >> "$tmp/build" <<'EOF'
printf 'RESULT=%s,%s,%s,%s\n' "$KVER" "$SSH_PUBLIC_KEY" "$TSW_MAC_ADDRESS" "$SUDO_NOPASSWD"
EOF

run() { env -i PATH="$PATH" HOME="$tmp" "$@" bash "$tmp/build"; }

output=$(run env)
[[ "$output" == "RESULT=6.12.114,,,1" ]]

cp "$repo/.env.example" "$tmp/.env"
output=$(run env SSH_PUBLIC_KEY=/incoming/key SUDO_NOPASSWD=0)
[[ "$output" == *"Loaded build settings from $tmp/.env"* ]]
[[ "$output" == *"RESULT=6.12.114,/incoming/key,,0"* ]]

cat > "$tmp/.env" <<'EOF'
KVER=6.12.114
SSH_PUBLIC_KEY=/configured/key
TSW_MAC_ADDRESS=02:12:34:56:78:9a
SUDO_NOPASSWD=0
PASSWORD=secret-test-value
EOF
output=$(cd / && run env SSH_PUBLIC_KEY=/incoming/key SUDO_NOPASSWD=1)
[[ "$output" == *"RESULT=6.12.114,/configured/key,02:12:34:56:78:9a,0"* ]]
[[ "$output" != *secret-test-value* ]]

printf 'KVER=\nSUDO_NOPASSWD=\n' > "$tmp/.env"
output=$(run env)
[[ "$output" == *"RESULT=6.12.114,,,1"* ]]

printf 'invalid shell syntax )\n' > "$tmp/.env"
if run env > /dev/null 2>&1; then
    echo "invalid .env was accepted" >&2
    exit 1
fi

echo "Build environment loading tests passed"
