# TSW-HA-Dashboard

Linux image build + local dashboard tooling for **Crestron TSW-1060 / TSW-760** touch panels (Amlogic S812).

This project builds a bootable Debian 12 (armhf) microSD image with a mainline Linux 6.12 kernel and a fullscreen kiosk, so a TSW panel can run a local web dashboard (Home Assistant / HAven) without touching the panel's internal eMMC. It also includes scripts and a small manager app for deploying and managing HAven configs on panels.

## What’s in this repo

- **Panel Linux image build** (`build/`, `kernel/`, component folders): builds a Debian 12 image for TSW-1060/TSW-760 with display/touch/sound/buttons/backlight/camera/mic/vdec support and a Firefox kiosk session.
- **On-panel components** (`sound/`, `backlight/`, `buttons/`, `mic/`, `net/`, `kiosk/`, `logo/`, `vdec/`, `camera/`): service scripts, configs, and small helpers installed into the image (and most can be installed manually on a running panel).
- **HAven deployment helpers** (`scripts/`, `haven/`): install HAven on a panel over SSH and upload/switch device configs.
- **HAven Manager** (`haven-manager/`): local web GUI for managing multiple panels/config versions.

## Supported panels

| Panel | Display | Notes |
|---|---:|---|
| TSW-1060 | 1280×800 | 10" |
| TSW-760 | 1024×600 | 7" |

## Quick start

1. **Build an image** (on Debian/Ubuntu/Arch x86_64 host, with an original Crestron SD image as source):
   - `sudo ./build/build_tsw1060_Ubuntu.sh <original-crestron-sd.img> [output.img]`
2. **Flash** the generated image to a separate microSD card (4 GB+).
3. **Boot** the panel from that card (eMMC is not modified).
4. **(Optional) Install HAven** on the panel over SSH:
   - `HAVEN_TOKEN=... SSHPASS=tsw ./scripts/install_haven_remote.sh tsw@<panel-ip>`

For full build/install/deploy instructions, see **[install.md](install.md)**.

## Repository layout

| Path | Purpose |
|---|---|
| [`build/`](build/) | Image build scripts for TSW-1060/TSW-760 (Ubuntu/Debian and Arch/CachyOS hosts) |
| [`scripts/`](scripts/) | Host-side deploy helpers (`install_haven_remote.sh`, `upload_haven_config.sh`) |
| [`kernel/`](kernel/) | DTS, kernel config, and patches used by the image build |
| [`kiosk/`](kiosk/) | Kiosk session (SDDM autologin, matchbox + Firefox ESR) |
| [`sound/`](sound/) | Audio bring-up (TFA9890/ZL38051), PulseAudio/ALSA config |
| [`backlight/`](backlight/) | Backlight control service |
| [`buttons/`](buttons/) | Side-button handling service |
| [`mic/`](mic/) | Microphone kernel module + check tool |
| [`net/`](net/) | Per-card MAC/service setup |
| [`camera/`](camera/) | Camera diagnostics helper |
| [`vdec/`](vdec/) | H.264 decoder firmware/check helper |
| [`logo/`](logo/) | Boot logo assets/tools |
| [`haven/`](haven/) | Local HAven theme/assets staged by the remote installer |
| [`haven-manager/`](haven-manager/) | Local GUI for managing panel HAven configs |
| `artifacts/` | Local image binaries/exports (gitignored) |

## Documentation

- [install.md](install.md) — build, flash, boot, deploy, and on-panel install instructions
- [haven/README.md](haven/README.md) — local HAven theme/customization assets
- [haven-manager/README.md](haven-manager/README.md) — HAven Manager GUI (run, features, notes)

## Upstream projects

- [TSW-Linux](https://github.com/mykhailosh/TSW-Linux) — original Crestron TSW Linux image/build project
- [HAven](https://github.com/TommySharpNZ/haven) — Home Assistant dashboard project used on the panels

## Hardware / project notes

- The panel eMMC is **not** touched by the SD image workflow; the original Crestron SD card is the recovery path.
- The build requires the **first 80 MiB** from an original Crestron SD image (U-Boot/env/FAT). That image is not included in this repository.
- Default image credentials are for local/lab setup (`tsw` / `tsw` by default in build scripts) — change the password for real deployments.
- Some hardware features are still evolving (see [INSTALL.md](INSTALL.md#hardware-notes) and component READMEs/scripts for details).

## Status / safety

This is a hardware-facing project. Validate on your own panel before relying on it, keep a backup of the original Crestron card image, and avoid power interruption while flashing cards.
