#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/root" "$tmp/bin"
sed -n '/^# Show the current Ethernet address/,/^# U-Boot environment on the microSD/{ /^# U-Boot environment on the microSD/d; p; }' \
    "$repo/build_tsw_mainline.sh" > "$tmp/install"
ROOT="$tmp/root" bash -e "$tmp/install"

issue="$tmp/root/etc/issue.d/tsw-ip.issue"
hook="$tmp/root/etc/dhcp/dhclient-exit-hooks.d/tsw-issue"
printf '%s\n\n' 'IP address (eth0): \4{eth0}' > "$tmp/expected"
cmp "$tmp/expected" "$issue"
[[ "$(stat -c %a "$issue")" == 644 && "$(stat -c %a "$hook")" == 755 ]]
sh -n "$hook"
run-parts --list "$(dirname "$hook")" | grep -Fx "$hook" > /dev/null

cat > "$tmp/bin/agetty" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$RELOAD_LOG"
exit "${RELOAD_STATUS:-0}"
EOF
chmod +x "$tmp/bin/agetty"
sed "s|/sbin/agetty|$tmp/bin/agetty|" "$hook" > "$tmp/test-hook"
export RELOAD_LOG="$tmp/reload.log"
for reason in BOUND RENEW REBIND REBOOT EXPIRE FAIL RELEASE STOP TIMEOUT; do
    interface=eth0 reason="$reason" sh "$tmp/test-hook"
done
[[ "$(grep -c '^--reload$' "$RELOAD_LOG")" == 9 ]]
interface=eth1 reason=BOUND sh "$tmp/test-hook"
interface=eth0 reason=PREINIT sh "$tmp/test-hook"
[[ "$(wc -l < "$RELOAD_LOG")" == 9 ]]
if interface=eth0 reason=BOUND RELOAD_STATUS=1 sh "$tmp/test-hook"; then
    echo "DHCP hook suppressed agetty failure" >&2
    exit 1
fi
echo "Login IP banner tests passed"
