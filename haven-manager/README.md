# HAven Manager

Small local GUI for managing HAven configs on multiple Crestron TSW panels.

## Features

- Modern dark web UI (Home Assistant-inspired)
- Device inventory (add/edit/delete) with per-device SSH password and HA token storage
- Open a device dashboard in the browser
- Fleet + per-device health checks (HTTP reachability/latency)
- Config version management (save snapshots, upload/import config JSON, view/copy/edit-as-new, set current, delete)
- "Set current" deploys the selected version to the panel and reloads the kiosk
- Configs are cached on the panel at `/srv/haven/configs/<device_name>/<version_id>.json`, so switching back to a version already on the panel does not re-upload it
- Pull live config from a device over SSH
- Set per-device screen dim and sleep timers over SSH (`DIM_AFTER` / `OFF_AFTER` in `/etc/default/tsw-backlight`)
- Reboot a device over SSH (`systemctl reboot`) using the stored SSH password or an optional prompt
- Upload/import a new config file and deploy a selected version to a device via `../scripts/upload_haven_config.sh` (with kiosk reload)

## Run

```bash
cd haven-manager
python3 app.py
```

Then open `http://127.0.0.1:8095`.

Optional env vars:

- `HAVEN_MANAGER_HOST` (default `127.0.0.1`)
- `HAVEN_MANAGER_PORT` (default `8095`)

## Notes

- Data is stored locally in `haven-manager/data/devices.json` and `haven-manager/data/versions/`.
- Health checks use `http://<host>:<web_port>/index.html?device=<device_name>`.
- "Pull from device", "Upload", and "Set current" use `ssh`/`scp` and the repo's `scripts/upload_haven_config.sh`; the stored SSH password is used automatically, and the password prompt is hidden when one is saved. Leave it blank to use SSH keys.
- The stored HA token is injected into deployed configs as `device.ha_token`.
- Uploaded configs are cached at `/srv/haven/configs/<device_name>/<version_id>.json`, copied to the active `/srv/haven/devices/<device_name>.json`, and the kiosk is reloaded. Later switches reuse the cached copy on the panel.
- SSH passwords and HA tokens are stored in plain text in `data/devices.json` (mode `0600`). Treat that file as sensitive.
