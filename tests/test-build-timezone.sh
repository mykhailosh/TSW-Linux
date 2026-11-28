#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/root/etc" "$tmp/root/usr/share/zoneinfo/Etc" \
    "$tmp/root/usr/share/zoneinfo/America"
for folder in kernel sound backlight buttons mic net vdec rootfs logo plymouth; do
    ln -s "$repo/$folder" "$tmp/$folder"
done
printf '#!/bin/sh\necho 0\n' > "$tmp/bin/id"
chmod +x "$tmp/bin/id"
: > "$tmp/input.img"
sed '/^# --- 0\. U-Boot environment/,$d' "$repo/build_tsw_mainline.sh" > "$tmp/preflight"
printf 'printf "TIMEZONE=%%s\\nPACKAGES=%%s\\n" "$TSW_TIMEZONE" "$PACKAGES"\n' >> "$tmp/preflight"
preflight() {
    env -i PATH="$tmp/bin:$PATH" HOME="$tmp" WORK="$tmp/work" "$@" \
        bash "$tmp/preflight" "$tmp/input.img" "$tmp/output.img" 2>&1
}

[[ "$(preflight env)" == *"TIMEZONE=Etc/UTC"* ]]
[[ "$(preflight env TSW_TIMEZONE=)" == *"TIMEZONE=Etc/UTC"* ]]
[[ "$(preflight env TSW_TIMEZONE=America/New_York)" == *"TIMEZONE=America/New_York"* ]]
[[ "$(preflight env TSW_TIMEZONE=Etc/GMT+5)" == *"TIMEZONE=Etc/GMT+5"* ]]
[[ ",$(preflight env | sed -n 's/^PACKAGES=//p')," == *",tzdata,"* ]]
for value in '../UTC' 'America/../UTC' '/etc/passwd' 'America//New_York' \
             'UTC;touch' $'UTC\ninvalid'; do
    if output=$(preflight env TSW_TIMEZONE="$value"); then
        echo "invalid TSW_TIMEZONE was accepted" >&2
        exit 1
    fi
    [[ "$output" == *"TSW_TIMEZONE must be a timezone name"* ]]
done
[[ "$(preflight env KERNEL_ONLY=1 TSW_TIMEZONE=../invalid)" == *"TIMEZONE=../invalid"* ]]
printf 'TSW_TIMEZONE=America/New_York\n' > "$tmp/.env"
[[ "$(preflight env TSW_TIMEZONE=UTC)" == *"TIMEZONE=America/New_York"* ]]

cp /usr/share/zoneinfo/Etc/UTC "$tmp/root/usr/share/zoneinfo/Etc/UTC"
cp /usr/share/zoneinfo/America/New_York "$tmp/root/usr/share/zoneinfo/America/New_York"
ln -s Etc/UTC "$tmp/root/usr/share/zoneinfo/UTC"
printf 'not a timezone\n' > "$tmp/root/usr/share/zoneinfo/not-zone"
ln -s "$tmp/input.img" "$tmp/root/usr/share/zoneinfo/outside"
cat > "$tmp/install" <<'EOF'
set -euo pipefail
die() { echo "$*" >&2; exit 1; }
EOF
sed -n '/^# Set the timezone after package installation/,/^# Plymouth starts/{ /^# Plymouth starts/d; p; }' \
    "$repo/build_tsw_mainline.sh" >> "$tmp/install"
install_timezone() {
    ROOT="$tmp/root" TSW_TIMEZONE="$1" bash "$tmp/install"
}
install_timezone Etc/UTC
[[ "$(readlink "$tmp/root/etc/localtime")" == /usr/share/zoneinfo/Etc/UTC ]]
[[ "$(cat "$tmp/root/etc/timezone")" == Etc/UTC ]]
install_timezone UTC
[[ "$(readlink "$tmp/root/etc/localtime")" == /usr/share/zoneinfo/UTC ]]
install_timezone America/New_York
[[ "$(readlink "$tmp/root/etc/localtime")" == /usr/share/zoneinfo/America/New_York ]]
[[ "$(cat "$tmp/root/etc/timezone")" == America/New_York ]]
[[ "$(TZ=":$tmp/root/usr/share/zoneinfo/America/New_York" date -d @1704067200 +%z)" == -0500 ]]
[[ "$(TZ=":$tmp/root/usr/share/zoneinfo/America/New_York" date -d @1720051200 +%z)" == -0400 ]]
for value in America/Unknown not-zone outside; do
    if install_timezone "$value" > "$tmp/error" 2>&1; then
        echo "invalid target timezone was accepted: $value" >&2
        exit 1
    fi
    grep -q TSW_TIMEZONE "$tmp/error"
done
[[ "$(cat "$tmp/root/etc/timezone")" == America/New_York ]]
echo "Timezone build tests passed"
