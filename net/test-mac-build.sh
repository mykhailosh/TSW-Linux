#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/etc/default" "$tmp/usr/local/sbin" "$tmp/etc/systemd/system" "$tmp/bin"
ROOT=$tmp
NET=$repo/net

eval "$(sed -n '/^validate_tsw_mac() {/,/^}/p' "$repo/build_tsw_mainline.sh")"
for address in 02:12:34:56:78:9a aA:BB:cc:DD:ee:FF; do
    validate_tsw_mac "$address"
done
for address in 00:00:00:00:00:00 01:00:5e:00:00:01 ff:ff:ff:ff:ff:ff \
               '02:12:34:56:78' '02:12:34:56:78:gg' '02:12:34:56:78:9a;echo bad'; do
    if validate_tsw_mac "$address"; then
        echo "accepted invalid MAC: $address" >&2
        exit 1
    fi
done

install_mac() {
    eval "$(sed -n '/^# MAC: a supplied address/,/^# Microphone:/p' "$repo/build_tsw_mainline.sh")"
}
unset TSW_MAC_ADDRESS
eval "$(sed -n '/^TSW_MAC_ADDRESS=/p' "$repo/build_tsw_mainline.sh")"
install_mac
[ ! -e "$tmp/etc/default/tsw-mac" ]
TSW_MAC_ADDRESS=
install_mac
[ ! -e "$tmp/etc/default/tsw-mac" ]
TSW_MAC_ADDRESS=02:12:34:56:78:9a
install_mac
[ "$(cat "$tmp/etc/default/tsw-mac")" = "MAC=$TSW_MAC_ADDRESS" ]

cat > "$tmp/bin/ip" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$IP_LOG"
EOF
chmod +x "$tmp/bin/ip"
export IP_LOG="$tmp/ip.log" TSW_MAC_CONF="$tmp/etc/default/tsw-mac"
PATH="$tmp/bin:$PATH" env -u MAC sh "$repo/net/tsw-mac"
grep -qx 'link set dev eth0 address 02:12:34:56:78:9a' "$IP_LOG"

rm "$TSW_MAC_CONF"
: > "$IP_LOG"
PATH="$tmp/bin:$PATH" env -u MAC sh "$repo/net/tsw-mac"
random_mac=$(sed -n 's/^MAC=//p' "$TSW_MAC_CONF")
validate_tsw_mac "$random_mac"
PATH="$tmp/bin:$PATH" env -u MAC sh "$repo/net/tsw-mac"
[ "$(sed -n 's/^MAC=//p' "$TSW_MAC_CONF")" = "$random_mac" ]
echo "MAC build and first-boot tests passed"
