# Install / Build / Deploy

This document covers how to build the TSW-HA-Dashboard image, flash/boot it, and deploy the HAven kiosk/config tooling.

> **Safety:** Back up the original Crestron SD card image before experimenting. The SD image workflow does **not** modify the panel eMMC, but the original card is your recovery path.

## Contents

- [Prerequisites](#prerequisites)
- [Get the original Crestron SD image](#get-the-original-crestron-sd-image)
- [Build the image](#build-the-image)
- [Flash and boot](#flash-and-boot)
- [First login / checks](#first-login--checks)
- [Deploy HAven to a panel](#deploy-haven-to-a-panel)
- [Upload/switch HAven configs](#uploadswitch-haven-configs)
- [HAven Manager GUI](#haven-manager-gui)
- [Install components on a running panel](#install-components-on-a-running-panel)
- [Hardware notes](#hardware-notes)

## Prerequisites

### Host for building images

- x86_64 Linux host
- One of:
  - Debian 12 / Ubuntu 22.04+ (including 26.04)
  - Arch-based (Arch / CachyOS / Manjaro)
- `sudo` access, internet access, free disk space (several GB)
- An **original Crestron TSW SD card image** (or the original card to image)

The build scripts install required packages (cross compiler, debootstrap, qemu-user, mtools, etc.).

Notes:
- On Arch-based hosts, an AUR helper (`yay` or `paru`) is needed for the armhf cross compiler package used by the scripts.
- The Linux kernel build does not like spaces in paths; keep `WORK` / `KERNEL_DIR` paths space-free.
- Default work dir: `~/tsw-mainline-build` (or `WORK=...`).

### Host for remote deploy scripts

- `ssh`, `scp`, `python3`, `tar`
- `sshpass` only if you use password-based SSH (`SSHPASS`/`--password`)

## Get the original Crestron SD image

The build needs the original Crestron card image because it copies the first 80 MiB (U-Boot, environment, FAT partition). The image is panel-specific and may contain private data; do not commit it.

### Linux

Identify the card device (example `/dev/sdX` or `/dev/mmcblk0`):

```bash
lsblk -o NAME,SIZE,MODEL,TRAN
```

Unmount and make read-only:

```bash
sudo umount /dev/sdX?*
sudo blockdev --setro /dev/sdX
```

Read a full backup and verify:

```bash
sudo dd if=/dev/sdX of=crestron-card.img bs=4M conv=fsync status=progress
sudo cmp /dev/sdX crestron-card.img
```

To capture only what the build needs (faster), use `bs=1M count=80` and skip `cmp`.

### Windows

Use [USBImager](https://gitlab.com/bztsrc/usbimager) (regular build, not write-only). Run with `-a` so the Linux-type partitions are visible, then use **Read** (never Write).

## Build the image

Run the script matching your panel and host OS. The source image is the original Crestron SD image.

| Panel | Debian / Ubuntu host | Arch / CachyOS / Manjaro host |
|---|---|---|
| TSW-1060 | `sudo ./build/build_tsw1060_Ubuntu.sh <crestron-card.img> [output.img]` | `sudo ./build/build_tsw1060_CachyOS.sh <crestron-card.img> [output.img]` |
| TSW-760 | `sudo ./build/build_tsw760_Ubuntu.sh <crestron-card.img> [output.img]` | `sudo ./build/build_tsw760_CachyOS.sh <crestron-card.img> [output.img]` |

Defaults:
- Output: `tsw-1060-mainline.img` or `tsw-760-mainline.img`
- Work dir: `~/tsw-mainline-build`
- Log: `$WORK/build.log`

### Common build options (env vars)

| Variable | Purpose | Default |
|---|---|---|
| `WORK=dir` | Build work directory (no spaces) | `~/tsw-mainline-build` |
| `LOG_FILE=file` | Build log path | `$WORK/build.log` |
| `JOBS=N` | Parallel make jobs | `nproc` |
| `KERNEL_ONLY=1` | Build kernel/DTBs/modules only | off |
| `KVER=...` | Kernel version | script default (6.12.x) |
| `KERNEL_DIR=path` | Use existing prepared kernel source | download/extract |
| `IMG_MIB=...` | Output image size (MiB) | script default |
| `SUITE=...` / `MIRROR=...` | Debian debootstrap settings | `bookworm` / Debian mirror |
| `VDEC_FW_SRC=dir` | Local vendor H.264 microcode headers | downloaded |
| `DEBIAN_KEYRING=file` | Debian keyring for debootstrap (older Ubuntu) | system keyring path |
| `USER_NAME=tsw` | Default user | `tsw` |
| `PASSWORD=...` | Password for root and user | `tsw` |
| `NEW_HOSTNAME=...` | Hostname | panel-specific default |
| `KIOSK_URL=url` | Kiosk start URL | `http://192.168.20.130:8123` |
| `SND_VOLUME=60%` | Initial sound volume | `60%` |
| `DTB_DEFAULT=bypass` | Boot bypass DTB by default (no TFA DSP mode) | `dsp` |

Example:

```bash
sudo KIOSK_URL=http://192.168.20.130:8123 PASSWORD='change-me' \
  ./build/build_tsw1060_Ubuntu.sh ./crestron-card.img ./tsw1060-mainline.img
```

## Flash and boot

1. Write the generated image to a **separate** microSD card (4 GB+).
2. Keep the original Crestron card safe.
3. Insert the new card and boot the panel.

The panel boots from the card's kernel/DTB while leaving eMMC untouched.

### Flashing examples (Linux)

Double-check the target device before writing:

```bash
lsblk
sudo dd if=./tsw1060-mainline.img of=/dev/sdX bs=4M conv=fsync status=progress
sync
```

## First login / checks

- SSH: `tsw@<panel-ip>` (or `root@<panel-ip>`) using the password you built with (default `tsw`).
- Serial console: `ttyAML0` @ 115200.
- The screen should show the kiosk (Firefox ESR fullscreen).

Useful checks on the panel:

```bash
dmesg | grep tsw-
/usr/local/sbin/tsw-sound status
tsw-mic-check
```

If there is no sound, also check:

```bash
cat /proc/asound/cards
```

## Deploy HAven to a panel

`scripts/install_haven_remote.sh` installs HAven on the panel over SSH, stages local customizations from `haven/` (if present), installs a systemd service, and points the kiosk to the local HAven URL.

Example:

```bash
HAVEN_TOKEN='<home-assistant-long-lived-token>' SSHPASS='tsw' \
  ./scripts/install_haven_remote.sh tsw@192.168.10.10 --model tsw760 --ha-url http://192.168.20.130:8123
```

Useful options:
- `--model tsw760|tsw1060|auto`
- `--ha-url URL`
- `--device NAME`
- `--source DIR` (use local HAven source instead of cloning)
- `--no-restart` / `--dry-run`

See the script help:

```bash
./scripts/install_haven_remote.sh --help
```

## Upload/switch HAven configs

`scripts/upload_haven_config.sh` validates and uploads a HAven device JSON to `/srv/haven/devices/` on a panel.

Example:

```bash
SSHPASS='tsw' ./scripts/upload_haven_config.sh ./my-tsw760.json 192.168.10.10 --reload
```

Useful options:
- `--device NAME` (default: filename)
- `--version-id ID` (cache reusable config versions on panel)
- `--force-upload`
- `--reload` (restart SDDM/kiosk)
- `--allow-token` (permit `device.ha_token` in JSON)
- `--dry-run`

See the script help:

```bash
./scripts/upload_haven_config.sh --help
```

## HAven Manager GUI

`haven-manager/` is a local web UI for managing multiple panels and HAven config versions.

Run:

```bash
cd haven-manager
python3 app.py
```

Then open `http://127.0.0.1:8095` (or set `HAVEN_MANAGER_HOST` / `HAVEN_MANAGER_PORT`).

Details: [haven-manager/README.md](haven-manager/README.md)

## Install components on a running panel

Most component directories include an `install.sh` that can be run on a panel (as root, from that directory):

| Component | Install command | Notes |
|---|---|---|
| `sound/` | `sh install.sh` | Installs PulseAudio/ALSA config and TSW sound services |
| `backlight/` | `sh install.sh` | Backlight service; expects compatible DTB/kernel setup |
| `buttons/` | `sh install.sh` | Side buttons service; also run backlight install as noted in script |
| `mic/` | `make WORK=<build folder>` then `sh install.sh` | Builds/installs `snd-tsw-audin` module and check tool |
| `net/` | `sh install.sh` | MAC/service setup |
| `kiosk/` | `KIOSK_URL=... sh install.sh` | Configures SDDM + Firefox kiosk session |
| `logo/` | `sh install.sh [tsw760|remove]` | Installs/removes boot logo on FAT partition |

The build scripts already install these components into the generated image.

## Hardware notes

- **Do not touch:** GPIODV_0 (touch disappears), GPIODV_28 (backlight can remain off until power cycle), PMIC DCDC3, eMMC.
- **CPU:** fixed at 1.536 GHz (`cpufreq.off=1`); 1.608 GHz PLL setting is unstable on S812.
- **Sound:** 48 kHz only; keep playback path active (PulseAudio configured to avoid suspend) so I2S clock/TFA DSP profile remain stable.
- **Video decoder:** Meson8m2 H.264 support uses a local patch + firmware (`meson8_h264.bin`).
- **Camera:** present/experimental; capture pipeline is included but should be validated on hardware.
- **Boot logo:** loaded by U-Boot from FAT (`LOGO.BMP`) when present; otherwise Crestron logo from eMMC logo partition is shown.

For implementation details, see the component folders and build scripts under `build/`.
