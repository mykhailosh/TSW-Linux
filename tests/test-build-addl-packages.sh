#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/root/tmp"
for folder in kernel sound backlight buttons mic net vdec rootfs logo plymouth; do
    ln -s "$repo/$folder" "$tmp/$folder"
done
printf '#!/bin/sh\necho 0\n' > "$tmp/bin/id"
chmod +x "$tmp/bin/id"
: > "$tmp/input.img"
sed '/^# --- 0\. U-Boot environment/,$d' "$repo/build_tsw_mainline.sh" > "$tmp/preflight"
printf 'printf "PACKAGES=<%%s>\\n" "${ADDL_PACKAGE_LIST[*]}"\n' >> "$tmp/preflight"
printf 'ROOT=%q\n' "$tmp/root" >> "$tmp/preflight"
sed -n '/^cat > "\$ROOT\/tmp\/setup.sh" <<EOF$/,/^EOF$/p' "$repo/build_tsw_mainline.sh" >> "$tmp/preflight"
preflight() {
    env -i PATH="$tmp/bin:$PATH" HOME="$tmp" WORK="$tmp/work" "$@" \
        bash "$tmp/preflight" "$tmp/input.img" "$tmp/output.img" 2>&1
}

[[ "$(preflight env)" == *"PACKAGES=<>"* ]]
[[ "$(preflight env ADDL_PACKAGES=)" == *"PACKAGES=<>"* ]]
[[ "$(preflight env ADDL_PACKAGES='curl libstdc++6:armhf')" == *"PACKAGES=<curl libstdc++6:armhf>"* ]]
for value in '-y' 'curl;touch' 'curl$(touch)' $'curl\nid' 'bad/name'; do
    if output=$(preflight env ADDL_PACKAGES="$value"); then
        echo "invalid ADDL_PACKAGES was accepted" >&2
        exit 1
    fi
    [[ "$output" == *"ADDL_PACKAGES"* ]]
done

cat > "$tmp/.env" <<'EOF'
ADDL_PACKAGES="curl libstdc++6"
EOF
[[ "$(preflight env)" == *"PACKAGES=<curl libstdc++6>"* ]]

cat > "$tmp/bin/apt-get" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$ARGS_FILE"
EOF
chmod +x "$tmp/bin/apt-get"
export ARGS_FILE="$tmp/args"
sed -n '/^apt-get install -y --no-install-recommends /p' "$tmp/root/tmp/setup.sh" > "$tmp/apt-command"
[ -s "$tmp/apt-command" ]
PATH="$tmp/bin:$PATH" bash "$tmp/apt-command"
printf '%s\n' install -y --no-install-recommends udev pulseaudio pulseaudio-utils \
    libasound2-plugins plymouth curl libstdc++6 > "$tmp/expected"
cmp "$tmp/expected" "$tmp/args"
echo "Additional package tests passed"
