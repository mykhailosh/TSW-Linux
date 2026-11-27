#!/bin/bash
set -euo pipefail

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/sysdisk/device" "$tmp/sysdisk/queue" "$tmp/syspart" "$tmp/state"
export TEST_ROOT="$tmp"

cat > "$tmp/bin/mock" <<'EOF'
#!/bin/sh
set -eu
state=$TEST_ROOT/state
echo "${0##*/} $*" >> "$state/calls"
case "${0##*/}" in
    findmnt)
        if [ "$3" = MAJ:MIN ]; then
            if [ "$1" = -rn ]; then cat "$state/rootdev"; else printf '%s  \n' "$(cat "$state/rootdev")"; fi
        else echo ext4; fi ;;
    blkid) echo dos ;;
    partx)
        if [ "$1" = --update ]; then
            [ ! -e "$state/refresh-fails" ] || exit 1
            cat "$state/size" > "$TEST_ROOT/syspart/size"
        elif [ "$2" = -n ]; then
            echo "163840 $(cat "$state/size")"
        else
            printf '1 81920 81920\n2 163840 %s\n3 2048 2048\n' "$(cat "$state/size")"
            [ ! -e "$state/extra-part" ] || echo '4 390000 1000'
        fi ;;
    sfdisk)
        read -r size
        echo "${size#,}" > "$state/size" ;;
    resize2fs)
        [ ! -e "$state/resize-fails" ] || exit 1
        if [ ! -e "$state/resize-incomplete" ]; then
            echo $(( $(cat "$TEST_ROOT/syspart/size") / 8 )) > "$state/blocks"
        fi ;;
    dumpe2fs)
        printf 'Block count: %s\nBlock size: 4096\n' "$(cat "$state/blocks")" ;;
esac
EOF
chmod +x "$tmp/bin/mock"
for cmd in findmnt blkid partx sfdisk resize2fs dumpe2fs; do
    ln -s mock "$tmp/bin/$cmd"
done

sed -e "s|^PATH=.*|PATH=$tmp/bin:/usr/bin:/bin|" \
    -e "s|^sysdisk=.*|sysdisk=$tmp/sysdisk|" \
    -e "s|^syspart=.*|syspart=$tmp/syspart|" \
    -e "s|^marker=.*|marker=$tmp/state/done|" \
    "$(dirname "$0")/tsw-expand-root" > "$tmp/run"

reset_state() {
    rm -f "$tmp/state/"*
    echo SD > "$tmp/sysdisk/device/type"
    echo 512 > "$tmp/sysdisk/queue/logical_block_size"
    echo 400000 > "$tmp/sysdisk/size"
    echo 2 > "$tmp/syspart/partition"
    echo 179:2 > "$tmp/syspart/dev"
    echo 179:2 > "$tmp/state/rootdev"
    echo 163840 > "$tmp/syspart/start"
    echo 100000 | tee "$tmp/syspart/size" > "$tmp/state/size"
    echo 12500 > "$tmp/state/blocks"
}
run() { sh "$tmp/run" > "$tmp/state/output" 2>&1; }
assert_failed() { if run; then echo "expected failure" >&2; exit 1; fi; }
assert_no_writes() { ! grep -Eq '^(sfdisk|partx --update|resize2fs) ' "$tmp/state/calls"; }

reset_state
run
[ "$(cat "$tmp/state/size")" = 236160 ]
[ "$(cat "$tmp/syspart/size")" = 236160 ]
[ -e "$tmp/state/done" ]
grep -q '^sfdisk --no-reread -N 2 /dev/mmcblk0$' "$tmp/state/calls"

reset_state
echo 236160 | tee "$tmp/syspart/size" > "$tmp/state/size"
run
! grep -Eq '^(sfdisk|partx --update) ' "$tmp/state/calls"
[ -e "$tmp/state/done" ]

reset_state
echo 179:10 > "$tmp/state/rootdev"
assert_failed
assert_no_writes
[ ! -e "$tmp/state/done" ]

reset_state
echo MMC > "$tmp/sysdisk/device/type"
assert_failed
[ ! -e "$tmp/state/calls" ]

reset_state
touch "$tmp/state/extra-part"
assert_failed
assert_no_writes

reset_state
touch "$tmp/state/refresh-fails"
assert_failed
[ "$(cat "$tmp/state/size")" = 236160 ]
[ ! -e "$tmp/state/done" ]
! grep -q '^resize2fs ' "$tmp/state/calls"
rm "$tmp/state/refresh-fails"
: > "$tmp/state/calls"
run
! grep -q '^sfdisk ' "$tmp/state/calls"
[ -e "$tmp/state/done" ]

reset_state
touch "$tmp/state/resize-incomplete"
assert_failed
[ ! -e "$tmp/state/done" ]

reset_state
touch "$tmp/state/resize-fails"
assert_failed
[ ! -e "$tmp/state/done" ]

reset_state
echo 5000000000 > "$tmp/sysdisk/size"
run
[ "$(cat "$tmp/state/size")" = 4294803456 ]
[ -e "$tmp/state/done" ]
echo "First-boot expansion tests passed"
