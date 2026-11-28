#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/root/tmp" "$tmp/root/usr/local/sbin" "$tmp/root/etc/systemd/system"
for folder in kernel sound backlight buttons mic net vdec rootfs logo plymouth; do
    ln -s "$repo/$folder" "$tmp/$folder"
done
printf '#!/bin/sh\necho 0\n' > "$tmp/bin/id"
chmod +x "$tmp/bin/id"
: > "$tmp/input.img"
sed '/^# --- 0\. U-Boot environment/,$d' "$repo/build_tsw_mainline.sh" > "$tmp/preflight"
printf 'printf "PACKAGES=%%s\\n" "$PACKAGES"\nROOT=%q\n' "$tmp/root" >> "$tmp/preflight"
sed -n '/^cat > "\$ROOT\/tmp\/setup.sh" <<EOF$/,/^EOF$/p' "$repo/build_tsw_mainline.sh" >> "$tmp/preflight"
output=$(env -i PATH="$tmp/bin:$PATH" HOME="$tmp" WORK="$tmp/work" \
    bash "$tmp/preflight" "$tmp/input.img" "$tmp/output.img")
packages=",${output#*PACKAGES=},"
[[ "$packages" == *",systemd-timesyncd,"* && "$packages" != *",ntpsec-ntpdate,"* ]]
grep -Eq '^systemctl enable .*systemd-timesyncd\.service( |$)' "$tmp/root/tmp/setup.sh"

sed -n '/^# Reduce periodic clock timestamp writes/,/^# Keep journal logs in RAM/{ /^# Keep journal logs in RAM/d; p; }' \
    "$repo/build_tsw_mainline.sh" > "$tmp/install-timesync"
ROOT="$tmp/root" bash -e "$tmp/install-timesync"
printf '[Time]\nSaveIntervalSec=24h\n' > "$tmp/expected-timesync"
cmp "$tmp/expected-timesync" "$tmp/root/etc/systemd/timesyncd.conf.d/tsw-save-interval.conf"

sed -n '/^# Boot finished: reset the U-Boot counters/,/^# Sound:/{ /^# Sound:/d; p; }' \
    "$repo/build_tsw_mainline.sh" > "$tmp/install"
ROOT="$tmp/root" bash -e "$tmp/install"
! grep -q 'network-online.target' "$tmp/root/etc/systemd/system/tsw-bootok.service"
cat > "$tmp/bin/fw_printenv" <<'EOF'
#!/bin/sh
case "$2" in
    boot_retry) echo 3 ;;
    golden_boot_retry) echo 0 ;;
    *) exit 1 ;;
esac
EOF
cat > "$tmp/bin/fw_setenv" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$COUNTERS_LOG"
EOF
cat > "$tmp/bin/ntpdate" <<'EOF'
#!/bin/sh
echo called >> "$NTP_LOG"
exit 1
EOF
cat > "$tmp/bin/sleep" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$tmp/bin/fw_printenv" "$tmp/bin/fw_setenv" "$tmp/bin/ntpdate" "$tmp/bin/sleep"
export COUNTERS_LOG="$tmp/counters" NTP_LOG="$tmp/ntp"
PATH="$tmp/bin:$PATH" sh "$tmp/root/usr/local/sbin/tsw-bootok" > /dev/null
grep -qx 'boot_retry 0' "$COUNTERS_LOG"
[[ "$(wc -l < "$COUNTERS_LOG")" == 1 && ! -e "$NTP_LOG" ]]
echo "Time synchronization build tests passed"
