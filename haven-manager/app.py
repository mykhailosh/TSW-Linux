#!/usr/bin/env python3
import base64
import json
import mimetypes
import os
import re
import subprocess
import sys
import threading
import time
import uuid
from datetime import datetime, timezone
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.error import URLError
from urllib.parse import urlparse
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parent
STATIC = ROOT / "static"
DATA_DIR = ROOT / "data"
VERSIONS_DIR = DATA_DIR / "versions"
DATA_FILE = DATA_DIR / "devices.json"
REPO = ROOT.parent
UPLOAD_SCRIPT = REPO / "scripts" / "upload_haven_config.sh"
LOCK = threading.Lock()


def now_iso():
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


def load_db():
    if not DATA_FILE.exists():
        return {"devices": []}
    with DATA_FILE.open() as f:
        return json.load(f)


def save_db(db):
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    tmp = DATA_FILE.with_suffix(".tmp")
    with tmp.open("w") as f:
        json.dump(db, f, indent=2)
        f.write("\n")
    tmp.replace(DATA_FILE)
    try:
        os.chmod(DATA_FILE, 0o600)
    except OSError:
        pass


def get_device(db, device_id):
    for d in db["devices"]:
        if d["id"] == device_id:
            return d
    return None


def slug(name):
    value = re.sub(r"[^A-Za-z0-9._-]+", "-", name.strip()).strip("-")
    return value or "device"


def device_dir(device_id):
    p = VERSIONS_DIR / device_id
    p.mkdir(parents=True, exist_ok=True)
    return p


def version_path(device_id, version_id):
    return device_dir(device_id) / f"{version_id}.json"


def version_meta_path(device_id):
    return device_dir(device_id) / "index.json"


def load_versions(device_id):
    p = version_meta_path(device_id)
    if not p.exists():
        return {"versions": [], "current": None}
    with p.open() as f:
        return json.load(f)


def save_versions(device_id, data):
    p = version_meta_path(device_id)
    tmp = p.with_suffix(".tmp")
    with tmp.open("w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    tmp.replace(p)


def parse_timer_seconds(value, label):
    try:
        seconds = int(value)
    except (TypeError, ValueError):
        raise ValueError(f"{label} must be a whole number of seconds")
    if seconds < 0 or seconds > 86400:
        raise ValueError(f"{label} must be between 0 and 86400 seconds (0 = never)")
    return seconds


def normalize_device(payload, existing=None):
    name = str(payload.get("name", "")).strip()
    host = str(payload.get("host", "")).strip()
    if not name:
        raise ValueError("name is required")
    if not host:
        raise ValueError("host is required")
    ssh_password = payload["ssh_password"] if "ssh_password" in payload else (existing or {}).get("ssh_password", "")
    ha_token = payload["ha_token"] if "ha_token" in payload else (existing or {}).get("ha_token", "")
    dim_after = payload["dim_after"] if "dim_after" in payload else (existing or {}).get("dim_after", 60)
    off_after = payload["off_after"] if "off_after" in payload else (existing or {}).get("off_after", 600)
    device = existing.copy() if existing else {}
    device.update({
        "id": existing["id"] if existing else str(uuid.uuid4()),
        "name": name,
        "host": host,
        "model": str(payload.get("model", "tsw760")).strip() or "tsw760",
        "device_name": str(payload.get("device_name", payload.get("model", "tsw760"))).strip() or "tsw760",
        "ssh_user": str(payload.get("ssh_user", "tsw")).strip() or "tsw",
        "ssh_port": int(payload.get("ssh_port", 22) or 22),
        "web_port": int(payload.get("web_port", 8124) or 8124),
        "ssh_password": "" if ssh_password is None else str(ssh_password),
        "ha_token": "" if ha_token is None else str(ha_token).strip(),
        "dim_after": parse_timer_seconds(dim_after, "Dim timer"),
        "off_after": parse_timer_seconds(off_after, "Sleep timer"),
        "ha_url": str(payload.get("ha_url", "")).strip(),
        "notes": str(payload.get("notes", "")).strip(),
        "created_at": existing.get("created_at", now_iso()) if existing else now_iso(),
        "updated_at": now_iso(),
    })
    if device["model"] not in ("tsw760", "tsw1060", "other"):
        raise ValueError("model must be tsw760, tsw1060, or other")
    if not re.fullmatch(r"[A-Za-z0-9._:-]+", device["host"]):
        raise ValueError("host contains invalid characters")
    if not re.fullmatch(r"[A-Za-z0-9_-]+", device["device_name"]):
        raise ValueError("device_name may only contain letters, digits, _ and -")
    if not re.fullmatch(r"[A-Za-z0-9._-]+", device["ssh_user"]):
        raise ValueError("ssh_user contains invalid characters")
    return device


def read_json_body(handler):
    length = int(handler.headers.get("Content-Length", "0"))
    raw = handler.rfile.read(length) if length else b"{}"
    if not raw:
        return {}
    try:
        return json.loads(raw.decode("utf-8"))
    except Exception as e:
        raise ValueError(f"invalid JSON: {e}")


def json_response(handler, status, payload):
    body = json.dumps(payload).encode("utf-8")
    handler.send_response(status)
    handler.send_header("Content-Type", "application/json; charset=utf-8")
    handler.send_header("Content-Length", str(len(body)))
    handler.send_header("Cache-Control", "no-store")
    handler.end_headers()
    handler.wfile.write(body)


def text_response(handler, status, text, content_type="text/plain; charset=utf-8"):
    body = text.encode("utf-8")
    handler.send_response(status)
    handler.send_header("Content-Type", content_type)
    handler.send_header("Content-Length", str(len(body)))
    handler.end_headers()
    handler.wfile.write(body)


def check_health(device):
    url = f"http://{device['host']}:{device['web_port']}/index.html?device={device['device_name']}"
    start = time.time()
    try:
        req = Request(url, headers={"User-Agent": "haven-manager/1.0"})
        with urlopen(req, timeout=3) as resp:
            resp.read(256)
            ms = int((time.time() - start) * 1000)
            return {"online": True, "status_code": resp.status, "latency_ms": ms, "url": url, "checked_at": now_iso(), "error": None}
    except Exception as e:
        ms = int((time.time() - start) * 1000)
        err = str(e)
        if isinstance(e, URLError) and getattr(e, "reason", None):
            err = str(e.reason)
        return {"online": False, "status_code": None, "latency_ms": ms, "url": url, "checked_at": now_iso(), "error": err}


def list_versions_payload(device_id):
    data = load_versions(device_id)
    versions = sorted(data.get("versions", []), key=lambda v: v.get("created_at", ""), reverse=True)
    return {"versions": versions, "current": data.get("current")}


def save_version(device_id, payload):
    label = str(payload.get("label", "")).strip() or "snapshot"
    config = payload.get("config")
    if isinstance(config, str):
        config = json.loads(config)
    if not isinstance(config, dict):
        raise ValueError("config must be a JSON object")
    vid = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ") + "-" + uuid.uuid4().hex[:8]
    meta = {
        "id": vid,
        "label": label,
        "created_at": now_iso(),
        "size": len(json.dumps(config)),
        "summary": summarize_config(config),
    }
    with version_path(device_id, vid).open("w") as f:
        json.dump(config, f, indent=2)
        f.write("\n")
    data = load_versions(device_id)
    data.setdefault("versions", []).append(meta)
    save_versions(device_id, data)
    return meta


def summarize_config(config):
    device = config.get("device", {}) if isinstance(config, dict) else {}
    canvas = device.get("canvas", {}) if isinstance(device, dict) else {}
    pages = config.get("pages", []) if isinstance(config, dict) else []
    widgets = 0
    for p in pages if isinstance(pages, list) else []:
        if isinstance(p, dict) and isinstance(p.get("widgets"), list):
            widgets += len(p["widgets"])
    return {
        "name": device.get("name"),
        "width": canvas.get("width"),
        "height": canvas.get("height"),
        "pages": len(pages) if isinstance(pages, list) else 0,
        "widgets": widgets,
    }


def load_version_config(device_id, version_id):
    p = version_path(device_id, version_id)
    if not p.exists():
        return None
    with p.open() as f:
        return json.load(f)


def ssh_run(device, remote, password=None, timeout=15):
    password = password or device.get("ssh_password") or device.get("_password") or ""
    cmd = [
        "ssh",
        "-o", "StrictHostKeyChecking=accept-new",
        "-o", "ConnectTimeout=6",
        "-p", str(device["ssh_port"]),
        f"{device['ssh_user']}@{device['host']}",
        remote,
    ]
    env = os.environ.copy()
    if password:
        cmd = ["sshpass", "-e"] + cmd
        env["SSHPASS"] = password
    return subprocess.run(
        cmd,
        input=password + "\n" if password else None,
        capture_output=True,
        text=True,
        env=env,
        timeout=timeout,
    )


def pull_remote_config(device):
    proc = ssh_run(
        device,
        f"cat /srv/haven/devices/{device['device_name']}.json",
        timeout=15,
    )
    if proc.returncode != 0:
        err = proc.stderr.strip() or proc.stdout.strip() or "ssh failed"
        raise RuntimeError(err)
    return json.loads(proc.stdout)


def reboot_device(device, password=None):
    password = password or device.get("ssh_password") or device.get("_password") or ""
    remote = "sudo -S -p '' systemctl reboot" if password else "sudo -n systemctl reboot"
    proc = ssh_run(device, remote, password=password, timeout=30)
    combined = f"{proc.stdout}\n{proc.stderr}".lower()
    if proc.returncode != 0 and not any(
        marker in combined
        for marker in ("closed by remote host", "connection reset", "broken pipe")
    ):
        raise RuntimeError(proc.stderr.strip() or proc.stdout.strip() or "ssh failed")
    return {"ok": True}


DISPLAY_FILE = "/etc/default/tsw-backlight"


def _sudo_command(command, password):
    return f"sudo -S -p '' {command}" if password else f"sudo -n {command}"


def _display_seconds(values, key, default):
    try:
        return max(0, int(float(values.get(key, default))))
    except (TypeError, ValueError):
        return default


def read_display_settings(device, password=None):
    password = password or device.get("ssh_password") or device.get("_password") or ""
    proc = ssh_run(device, f"cat {DISPLAY_FILE}", password=password, timeout=15)
    if proc.returncode != 0:
        proc = ssh_run(
            device,
            _sudo_command(f"cat {DISPLAY_FILE}", password),
            password=password,
            timeout=15,
        )
    if proc.returncode != 0:
        raise RuntimeError(
            proc.stderr.strip() or proc.stdout.strip() or f"could not read {DISPLAY_FILE}"
        )
    values = {}
    for line in proc.stdout.splitlines():
        line = line.split("#", 1)[0].strip()
        if "=" in line:
            key, value = line.split("=", 1)
            values[key.strip()] = value.strip().strip("\"'")
    return {
        "dim_after": _display_seconds(values, "DIM_AFTER", 60),
        "off_after": _display_seconds(values, "OFF_AFTER", 600),
        "dim_level": _display_seconds(values, "DIM_LEVEL", 2),
    }


def apply_display_settings(device, dim_after, off_after, password=None):
    password = password or device.get("ssh_password") or device.get("_password") or ""
    script = (
        "set -e\n"
        f"f={DISPLAY_FILE}\n"
        '[ -f "$f" ] || { echo "missing $f" >&2; exit 1; }\n'
        f"if grep -q '^DIM_AFTER=' \"$f\"; then sed -i 's|^DIM_AFTER=.*|DIM_AFTER={dim_after}|' \"$f\"; else echo 'DIM_AFTER={dim_after}' >> \"$f\"; fi\n"
        f"if grep -q '^OFF_AFTER=' \"$f\"; then sed -i 's|^OFF_AFTER=.*|OFF_AFTER={off_after}|' \"$f\"; else echo 'OFF_AFTER={off_after}' >> \"$f\"; fi\n"
        "systemctl restart tsw-backlight\n"
    )
    encoded = base64.b64encode(script.encode()).decode()
    remote = (
        f"sudo -S -p '' sh -c \"printf '%s' '{encoded}' | base64 -d | sh\""
        if password
        else f"sudo -n sh -c \"printf '%s' '{encoded}' | base64 -d | sh\""
    )
    proc = ssh_run(device, remote, password=password, timeout=30)
    if proc.returncode != 0:
        raise RuntimeError(
            proc.stderr.strip() or proc.stdout.strip() or "could not update screen timers"
        )
    return {"dim_after": dim_after, "off_after": off_after}



def upload_version(device, version_id, password=None, force=False):
    config = load_version_config(device["id"], version_id)
    if config is None:
        raise ValueError("version not found")
    ha_token = (device.get("ha_token") or "").strip()
    if ha_token:
        config.setdefault("device", {})
        if isinstance(config["device"], dict):
            config["device"]["ha_token"] = ha_token
    tmp = DATA_DIR / f"upload-{device['id']}-{version_id}.json"
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    with tmp.open("w") as f:
        json.dump(config, f, indent=2)
        f.write("\n")
    try:
        cmd = [
            str(UPLOAD_SCRIPT),
            "--device", device["device_name"],
            "--ssh-user", device["ssh_user"],
            "--ssh-port", str(device["ssh_port"]),
            "--version-id", version_id,
            str(tmp),
            f"{device['ssh_user']}@{device['host']}",
            "--reload",
        ]
        env = os.environ.copy()
        if force:
            cmd.insert(1, "--force-upload")
        if ha_token:
            cmd.insert(1, "--allow-token")
        if password:
            cmd = cmd[:1] + ["--password", password] + cmd[1:]
        proc = subprocess.run(cmd, capture_output=True, text=True, env=env, timeout=120, cwd=str(REPO))
        return {
            "ok": proc.returncode == 0,
            "cached": "cache hit:" in proc.stdout,
            "returncode": proc.returncode,
            "stdout": proc.stdout[-8000:],
            "stderr": proc.stderr[-8000:],
        }
    finally:
        if tmp.exists():
            tmp.unlink()


class Handler(BaseHTTPRequestHandler):
    server_version = "HavenManager/1.0"

    def log_message(self, fmt, *args):
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    def do_GET(self):
        parsed = urlparse(self.path)
        path = parsed.path
        if path == "/api/devices":
            return self.handle_list_devices()
        m = re.fullmatch(r"/api/devices/([^/]+)/health", path)
        if m:
            return self.handle_health(m.group(1))
        m = re.fullmatch(r"/api/devices/([^/]+)/versions", path)
        if m:
            return self.handle_list_versions(m.group(1))
        m = re.fullmatch(r"/api/devices/([^/]+)/versions/([^/]+)", path)
        if m:
            return self.handle_get_version(m.group(1), m.group(2))
        m = re.fullmatch(r"/api/devices/([^/]+)/remote-config", path)
        if m:
            return self.handle_remote_config(m.group(1))
        m = re.fullmatch(r"/api/devices/([^/]+)/display", path)
        if m:
            return self.handle_get_display(m.group(1))
        if path == "/api/health":
            return self.handle_health_all()
        return self.serve_static(path)

    def do_POST(self):
        parsed = urlparse(self.path)
        path = parsed.path
        try:
            payload = read_json_body(self)
        except ValueError as e:
            return json_response(self, 400, {"error": str(e)})
        if path == "/api/devices":
            return self.handle_create_device(payload)
        m = re.fullmatch(r"/api/devices/([^/]+)/versions", path)
        if m:
            return self.handle_create_version(m.group(1), payload)
        m = re.fullmatch(r"/api/devices/([^/]+)/versions/([^/]+)/upload", path)
        if m:
            return self.handle_upload(m.group(1), m.group(2), payload)
        m = re.fullmatch(r"/api/devices/([^/]+)/versions/([^/]+)/current", path)
        if m:
            return self.handle_set_current(m.group(1), m.group(2), payload)
        m = re.fullmatch(r"/api/devices/([^/]+)/reboot", path)
        if m:
            return self.handle_reboot(m.group(1), payload)
        m = re.fullmatch(r"/api/devices/([^/]+)/display", path)
        if m:
            return self.handle_set_display(m.group(1), payload)
        return json_response(self, 404, {"error": "not found"})

    def do_PUT(self):
        parsed = urlparse(self.path)
        m = re.fullmatch(r"/api/devices/([^/]+)", parsed.path)
        if not m:
            return json_response(self, 404, {"error": "not found"})
        try:
            payload = read_json_body(self)
        except ValueError as e:
            return json_response(self, 400, {"error": str(e)})
        return self.handle_update_device(m.group(1), payload)

    def do_DELETE(self):
        parsed = urlparse(self.path)
        m = re.fullmatch(r"/api/devices/([^/]+)", parsed.path)
        if m:
            return self.handle_delete_device(m.group(1))
        m = re.fullmatch(r"/api/devices/([^/]+)/versions/([^/]+)", parsed.path)
        if m:
            return self.handle_delete_version(m.group(1), m.group(2))
        return json_response(self, 404, {"error": "not found"})

    def serve_static(self, path):
        if path == "/":
            path = "/index.html"
        safe = Path(os.path.normpath(path.lstrip("/")))
        if safe.is_absolute() or ".." in safe.parts:
            return text_response(self, 400, "bad path")
        file_path = (STATIC / safe).resolve()
        if not str(file_path).startswith(str(STATIC.resolve())) or not file_path.is_file():
            if path != "/index.html" and "." not in Path(path).name:
                file_path = STATIC / "index.html"
            else:
                return text_response(self, 404, "not found")
        ctype = mimetypes.guess_type(str(file_path))[0] or "application/octet-stream"
        body = file_path.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def handle_list_devices(self):
        with LOCK:
            db = load_db()
        return json_response(self, 200, {"devices": db["devices"]})

    def handle_create_device(self, payload):
        try:
            with LOCK:
                db = load_db()
                device = normalize_device(payload)
                db["devices"].append(device)
                save_db(db)
            return json_response(self, 201, {"device": device})
        except ValueError as e:
            return json_response(self, 400, {"error": str(e)})

    def handle_update_device(self, device_id, payload):
        try:
            with LOCK:
                db = load_db()
                existing = get_device(db, device_id)
                if not existing:
                    return json_response(self, 404, {"error": "device not found"})
                updated = normalize_device(payload, existing)
                db["devices"] = [updated if d["id"] == device_id else d for d in db["devices"]]
                save_db(db)
            return json_response(self, 200, {"device": updated})
        except ValueError as e:
            return json_response(self, 400, {"error": str(e)})

    def handle_delete_device(self, device_id):
        with LOCK:
            db = load_db()
            before = len(db["devices"])
            db["devices"] = [d for d in db["devices"] if d["id"] != device_id]
            if len(db["devices"]) == before:
                return json_response(self, 404, {"error": "device not found"})
            save_db(db)
        return json_response(self, 200, {"ok": True})

    def handle_health(self, device_id):
        with LOCK:
            db = load_db()
            device = get_device(db, device_id)
        if not device:
            return json_response(self, 404, {"error": "device not found"})
        return json_response(self, 200, {"health": check_health(device)})

    def handle_health_all(self):
        with LOCK:
            db = load_db()
            devices = list(db["devices"])
        results = {}
        threads = []

        def run(d):
            results[d["id"]] = check_health(d)

        for d in devices:
            t = threading.Thread(target=run, args=(d,), daemon=True)
            t.start()
            threads.append(t)
        for t in threads:
            t.join(timeout=4)
        return json_response(self, 200, {"health": results, "checked_at": now_iso()})

    def handle_list_versions(self, device_id):
        with LOCK:
            db = load_db()
            device = get_device(db, device_id)
        if not device:
            return json_response(self, 404, {"error": "device not found"})
        return json_response(self, 200, list_versions_payload(device_id))

    def handle_create_version(self, device_id, payload):
        with LOCK:
            db = load_db()
            device = get_device(db, device_id)
        if not device:
            return json_response(self, 404, {"error": "device not found"})
        try:
            with LOCK:
                meta = save_version(device_id, payload)
            return json_response(self, 201, {"version": meta, **list_versions_payload(device_id)})
        except Exception as e:
            return json_response(self, 400, {"error": str(e)})

    def handle_get_version(self, device_id, version_id):
        with LOCK:
            db = load_db()
            device = get_device(db, device_id)
        if not device:
            return json_response(self, 404, {"error": "device not found"})
        config = load_version_config(device_id, version_id)
        if config is None:
            return json_response(self, 404, {"error": "version not found"})
        return json_response(self, 200, {"config": config})

    def handle_delete_version(self, device_id, version_id):
        with LOCK:
            db = load_db()
            device = get_device(db, device_id)
            if not device:
                return json_response(self, 404, {"error": "device not found"})
            data = load_versions(device_id)
            before = len(data.get("versions", []))
            data["versions"] = [v for v in data.get("versions", []) if v.get("id") != version_id]
            if len(data["versions"]) == before:
                return json_response(self, 404, {"error": "version not found"})
            vp = version_path(device_id, version_id)
            if vp.exists():
                vp.unlink()
            if data.get("current") == version_id:
                # "current" means the version deployed on the panel, not just
                # the newest local snapshot, so do not pretend another one is live.
                data["current"] = None
            save_versions(device_id, data)
        return json_response(self, 200, {"ok": True, **list_versions_payload(device_id)})

    def handle_set_current(self, device_id, version_id, payload):
        with LOCK:
            db = load_db()
            device = get_device(db, device_id)
            if not device:
                return json_response(self, 404, {"error": "device not found"})
            data = load_versions(device_id)
            ids = {v.get("id") for v in data.get("versions", [])}
            if version_id not in ids:
                return json_response(self, 404, {"error": "version not found"})
        password = (payload or {}).get("password") or device.get("ssh_password") or None
        try:
            # The upload script reuses /srv/haven/configs/<device>/<version>.json
            # when it already exists, so switching back and forth does not
            # re-upload the config from the manager.
            result = upload_version(device, version_id, password=password, force=False)
        except Exception as e:
            return json_response(self, 400, {"error": str(e)})
        if not result["ok"]:
            return json_response(self, 502, result)
        with LOCK:
            data = load_versions(device_id)
            ids = {v.get("id") for v in data.get("versions", [])}
            if version_id not in ids:
                return json_response(self, 404, {"error": "version was deleted during deploy"})
            data["current"] = version_id
            save_versions(device_id, data)
        return json_response(self, 200, {**result, **list_versions_payload(device_id)})

    def handle_remote_config(self, device_id):
        with LOCK:
            db = load_db()
            device = get_device(db, device_id)
        if not device:
            return json_response(self, 404, {"error": "device not found"})
        try:
            config = pull_remote_config(device)
            return json_response(self, 200, {"config": config, "summary": summarize_config(config)})
        except Exception as e:
            return json_response(self, 502, {"error": str(e)})

    def handle_get_display(self, device_id):
        with LOCK:
            db = load_db()
            device = get_device(db, device_id)
        if not device:
            return json_response(self, 404, {"error": "device not found"})
        local = {
            "dim_after": _display_seconds(device, "dim_after", 60),
            "off_after": _display_seconds(device, "off_after", 600),
        }
        try:
            settings = read_display_settings(device)
        except Exception as e:
            return json_response(self, 200, {
                "display": local,
                "source": "local",
                "warning": str(e),
            })
        with LOCK:
            db = load_db()
            stored = get_device(db, device_id)
            if stored:
                stored["dim_after"] = settings["dim_after"]
                stored["off_after"] = settings["off_after"]
                save_db(db)
        return json_response(self, 200, {"display": settings, "source": "panel"})

    def handle_set_display(self, device_id, payload):
        with LOCK:
            db = load_db()
            device = get_device(db, device_id)
        if not device:
            return json_response(self, 404, {"error": "device not found"})
        if "dim_after" not in payload or "off_after" not in payload:
            return json_response(self, 400, {"error": "dim_after and off_after are required"})
        try:
            dim_after = parse_timer_seconds(payload.get("dim_after"), "Dim timer")
            off_after = parse_timer_seconds(payload.get("off_after"), "Sleep timer")
            if dim_after > 0 and off_after > 0 and off_after <= dim_after:
                raise ValueError("Sleep timer must be greater than the dim timer (or 0 = never)")
        except ValueError as e:
            return json_response(self, 400, {"error": str(e)})
        password = payload.get("password") or device.get("ssh_password") or None
        try:
            settings = apply_display_settings(device, dim_after, off_after, password=password)
        except Exception as e:
            return json_response(self, 502, {"error": str(e)})
        with LOCK:
            db = load_db()
            stored = get_device(db, device_id)
            if stored:
                stored["dim_after"] = settings["dim_after"]
                stored["off_after"] = settings["off_after"]
                save_db(db)
        return json_response(self, 200, {"ok": True, "display": settings})

    def handle_reboot(self, device_id, payload):
        with LOCK:
            db = load_db()
            device = get_device(db, device_id)
        if not device:
            return json_response(self, 404, {"error": "device not found"})
        password = (payload or {}).get("password") or device.get("ssh_password") or None
        try:
            reboot_device(device, password=password)
            return json_response(self, 200, {
                "ok": True,
                "message": f"Reboot command sent to {device['host']}",
            })
        except Exception as e:
            return json_response(self, 502, {"error": str(e)})

    def handle_upload(self, device_id, version_id, payload):
        with LOCK:
            db = load_db()
            device = get_device(db, device_id)
        if not device:
            return json_response(self, 404, {"error": "device not found"})
        password = payload.get("password") or device.get("ssh_password") or None
        try:
            result = upload_version(device, version_id, password=password, force=True)
            if result["ok"]:
                with LOCK:
                    data = load_versions(device_id)
                    ids = {v.get("id") for v in data.get("versions", [])}
                    if version_id in ids:
                        data["current"] = version_id
                        save_versions(device_id, data)
                result.update(list_versions_payload(device_id))
            status = 200 if result["ok"] else 502
            return json_response(self, status, result)
        except Exception as e:
            return json_response(self, 400, {"error": str(e)})


def seed_example():
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    if DATA_FILE.exists():
        return
    example = {
        "devices": [
            {
                "id": str(uuid.uuid4()),
                "name": "Kitchen Panel",
                "host": "192.168.10.10",
                "model": "tsw760",
                "device_name": "tsw760",
                "ssh_user": "tsw",
                "ssh_port": 22,
                "web_port": 8124,
                "ssh_password": "",
                "ha_url": "http://192.168.20.130:8123",
                "ha_token": "",
                "dim_after": 60,
                "off_after": 600,
                "notes": "Example device - edit or delete.",
                "created_at": now_iso(),
                "updated_at": now_iso(),
            }
        ]
    }
    save_db(example)


def main():
    host = os.environ.get("HAVEN_MANAGER_HOST", "127.0.0.1")
    port = int(os.environ.get("HAVEN_MANAGER_PORT", "8095"))
    seed_example()
    server = ThreadingHTTPServer((host, port), Handler)
    print(f"HAven Manager running at http://{host}:{port}")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
