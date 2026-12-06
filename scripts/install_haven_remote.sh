#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
# support running from scripts/ or from repo root
if [ -d "$HERE/haven" ] && [ -d "$HERE/kiosk" ]; then
  REPO_ROOT="$HERE"
fi

usage() {
  cat <<'EOF'
Usage: install_haven_remote.sh [options] <host>

Installs HAven locally on a Crestron TSW panel over SSH and points its kiosk at it.
<host> may be an IP, hostname or user@host (default user: tsw).

Options:
  --model tsw760|tsw1060|auto   Panel model; auto detects from /etc/hostname (default: auto)
  --ha-url URL                  Home Assistant URL (default: http://192.168.20.130:8123)
  --device NAME                 Device config name (default: tsw760 or tsw1060)
  --token TOKEN                 Long-lived HA token; HAVEN_TOKEN is preferred to keep it off the command line
  --ssh-user USER               SSH/sudo user (default: tsw)
  --ssh-port PORT               SSH port (default: 22)
  --password PASS               SSH/sudo password; SSHPASS is preferred
  --source DIR                  Local HAven source directory instead of cloning GitHub
  --repo URL                    HAven git repository (default: https://github.com/TommySharpNZ/haven.git)
  --bind ADDRESS                Static server bind address (default: 0.0.0.0, LAN-accessible)
  --force                       Replace an existing device config with the generated one
  --no-restart                  Do not restart SDDM/the kiosk
  --dry-run                     Print the plan without contacting the panel
  -h, --help                    Show this help

Examples:
  HAVEN_TOKEN=... SSHPASS=tsw ./scripts/install_haven_remote.sh tsw@192.168.10.10
  SSHPASS=tsw ./scripts/install_haven_remote.sh 192.168.10.10 --model tsw1060 --ha-url https://ha.example.com
  ./scripts/install_haven_remote.sh tsw@192.168.10.10 --dry-run
EOF
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }

HOST=""
SSH_USER="tsw"
SSH_PORT="22"
MODEL="auto"
HA_URL=""
DEVICE=""
TOKEN="${HAVEN_TOKEN:-}"
SOURCE=""
REPO_URL="https://github.com/TommySharpNZ/haven.git"
BIND="0.0.0.0"
PASSWORD="${SSHPASS:-}"
FORCE=0
DRY_RUN=0
NO_RESTART=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --model|--ha-url|--device|--token|--ssh-user|--ssh-port|--password|--source|--repo|--bind)
      [ "$#" -ge 2 ] || die "$1 needs a value"
      case "$1" in
        --model) MODEL="$2" ;;
        --ha-url) HA_URL="$2" ;;
        --device) DEVICE="$2" ;;
        --token) TOKEN="$2" ;;
        --ssh-user) SSH_USER="$2" ;;
        --ssh-port) SSH_PORT="$2" ;;
        --password) PASSWORD="$2" ;;
        --source) SOURCE="$2" ;;
        --repo) REPO_URL="$2" ;;
        --bind) BIND="$2" ;;
      esac
      shift 2
      ;;
    --force) FORCE=1; shift ;;
    --no-restart) NO_RESTART=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) die "unknown option: $1" ;;
    *)
      [ -z "$HOST" ] || die "unexpected argument: $1"
      HOST="$1"
      shift
      ;;
  esac
done

[ -n "$HOST" ] || die "missing host; see --help"
case "$HOST" in
  *@*) ;;
  *) HOST="$SSH_USER@$HOST" ;;
esac

command -v ssh >/dev/null || die "ssh not found"
command -v scp >/dev/null || die "scp not found"
command -v python3 >/dev/null || die "python3 not found locally"
command -v tar >/dev/null || die "tar not found"
if [ -n "$PASSWORD" ]; then
  command -v sshpass >/dev/null || die "sshpass not found (install it or use an SSH key and passwordless sudo)"
  export SSHPASS="$PASSWORD"
fi

if [ "$DRY_RUN" -eq 1 ]; then
  log "dry run: host=$HOST model=$MODEL device=${DEVICE:-<auto>} ha_url=$HA_URL token=$([ -n "$TOKEN" ] && printf provided || printf none)"
  log "would stage HAven from ${SOURCE:-$REPO_URL}, install /srv/haven, serve on $BIND:8124, and set the kiosk to http://127.0.0.1:8124/index.html?device=<device>"
  exit 0
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/haven-install.XXXXXX")" || die "cannot create work directory"
trap 'rm -rf "$WORK"' EXIT
CONTROL="$WORK/ssh.sock"

SSH_CMD=(ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 -o ControlMaster=auto -o ControlPath="$CONTROL" -o ControlPersist=10m -p "$SSH_PORT")
SCP_CMD=(scp -o StrictHostKeyChecking=accept-new -o ControlPath="$CONTROL" -P "$SSH_PORT")
if [ -n "${SSHPASS:-}" ]; then
  SSH_CMD=(sshpass -e "${SSH_CMD[@]}")
  SCP_CMD=(sshpass -e "${SCP_CMD[@]}")
fi

rsh() { "${SSH_CMD[@]}" "$HOST" "$@"; }
rscp_put() { "${SCP_CMD[@]}" "$1" "$HOST:$2"; }
rscp_get() { "${SCP_CMD[@]}" "$HOST:$1" "$2"; }
rsudo() {
  local encoded remote
  encoded="$(printf '%s' "$*" | base64 | tr -d '\n')"
  remote="sudo -S -p '' sh -c \"printf '%s' '$encoded' | base64 -d | sh\""
  if [ -n "${SSHPASS:-}" ]; then
    printf '%s\n' "$SSHPASS" | "${SSH_CMD[@]}" "$HOST" "$remote"
  else
    remote="sudo -n sh -c \"printf '%s' '$encoded' | base64 -d | sh\""
    "${SSH_CMD[@]}" "$HOST" "$remote"
  fi
}

log "checking $HOST"
rsh 'command -v python3 >/dev/null && command -v systemctl >/dev/null && command -v ss >/dev/null && echo panel-ok' | grep -qx panel-ok || die "panel lacks python3, systemctl or ss"

if [ "$MODEL" = auto ]; then
  PANEL_HOSTNAME="$(rsh cat /etc/hostname | tr -d '\r')"
  case "$PANEL_HOSTNAME" in
    *760*) MODEL=tsw760 ;;
    *1060*) MODEL=tsw1060 ;;
    *) die "cannot detect the model from hostname '$PANEL_HOSTNAME'; pass --model" ;;
  esac
  log "detected $MODEL from hostname $PANEL_HOSTNAME"
fi

case "$MODEL" in
  tsw760) WIDTH=1024; HEIGHT=600 ;;
  tsw1060) WIDTH=1280; HEIGHT=800 ;;
  *) die "unsupported model: $MODEL (use tsw760 or tsw1060)" ;;
esac
[ -n "$DEVICE" ] || DEVICE="$MODEL"

HA_URL="${HA_URL%/}"
read -r HA_HOST HA_PORT < <(python3 - "$HA_URL" <<'PY'
import sys
from urllib.parse import urlparse
u = urlparse(sys.argv[1])
print(u.hostname or '', u.port or (443 if u.scheme == 'https' else 80))
PY
)
[ -n "$HA_HOST" ] || die "invalid --ha-url: $HA_URL"

rsh python3 - "$HA_URL" <<'PY'
import sys, urllib.request
try:
    print('HA status:', urllib.request.urlopen(sys.argv[1], timeout=5).status)
except Exception as exc:
    print('HA unreachable:', exc)
    sys.exit(1)
PY

if [ -n "$TOKEN" ]; then
  rsh python3 - "$HA_URL" "$TOKEN" <<'PY'
import sys, urllib.request
url = sys.argv[1].rstrip('/') + '/api/'
req = urllib.request.Request(url, headers={'Authorization': 'Bearer ' + sys.argv[2]})
try:
    print('HA token status:', urllib.request.urlopen(req, timeout=5).status)
except Exception as exc:
    print('HA token rejected:', exc)
    sys.exit(1)
PY
fi

log "staging HAven"
rm -rf "$WORK/haven"
if [ -n "$SOURCE" ]; then
  [ -d "$SOURCE" ] || die "source directory not found: $SOURCE"
  mkdir -p "$WORK/haven"
  cp -a "$SOURCE"/. "$WORK/haven"/
else
  command -v git >/dev/null || die "git not found; use --source or install git"
  git clone --depth 1 "$REPO_URL" "$WORK/haven" >/dev/null
fi
mkdir -p "$WORK/haven/devices"
[ -f "$WORK/haven/index.html" ] || die "no index.html in staged HAven source"

# Physical Up/Down side buttons send arrow keys; make HAven use them to change page.
python3 - "$WORK/haven/app.js" <<'PY'
import sys
path = sys.argv[1]
src = open(path).read()
marker = '// ---- Keyboard / side-button arrow navigation'
if marker in src:
    print('arrow-key navigation already present')
else:
    anchor = '  // ---- Return-to-default timer ------------------------------'
    snippet = '''  // ---- Keyboard / side-button arrow navigation --------------
  document.addEventListener('keydown', function (e) {
    var t = e.target;
    var tag = (t && t.tagName) ? t.tagName.toLowerCase() : '';
    if (t && (t.isContentEditable || tag === 'input' || tag === 'textarea' || tag === 'select')) return;

    var pageIds = getNavigablePageIds();
    if (pageIds.length < 2) return;

    var idx = pageIds.indexOf(currentPage);
    if (idx === -1) idx = 0;

    var target = null;
    if (e.key === 'Home') {
      target = pageIds[0];
    } else if (e.key === 'ArrowLeft' || e.key === 'ArrowUp') {
      if (idx > 0) target = pageIds[idx - 1];
    } else if (e.key === 'ArrowRight' || e.key === 'ArrowDown') {
      if (idx < pageIds.length - 1) target = pageIds[idx + 1];
    }
    if (target === null) return;

    e.preventDefault();
    navigateTo(target);
    resetReturnTimer();
  }, true);

'''
    if anchor not in src:
        sys.exit('ERROR: cannot find HAven app.js anchor for arrow-key navigation')
    src = src.replace(anchor, snippet + anchor, 1)
    open(path, 'w').write(src)
    print('added arrow-key page navigation to app.js')
PY

# Overlay local HAven customizations (themes, etc.) when present.
if [ -d "$REPO_ROOT/haven" ]; then
  cp -a "$REPO_ROOT/haven"/. "$WORK/haven"/
  log "applied local HAven customizations from $REPO_ROOT/haven"
fi

BASE_CONFIG="$WORK/haven/devices/$DEVICE.json"
python3 - "$BASE_CONFIG" "$MODEL" "$WIDTH" "$HEIGHT" "$HA_URL" "$DEVICE" <<'PY'
import json, sys
path, model, width, height, ha_url, device = sys.argv[1:7]
W, H = int(width), int(height)
pad, gap, header_h = 20, 14, 64
theme = {"style":"home-assistant","colors":{"background":"#111418","surface":"#1c1f24","surface2":"#2a2f36","primary":"#4fc3f7","warning":"#ffb74d","danger":"#ef5350","text":"#e1e1e1","text_dim":"#c7c7c7","text_muted":"#9b9b9b","icon_inactive":"#6f6f6f"},"font_size":16}

def header(title, subtitle, active_page, pid_prefix):
    items = [
        {"id":f"{pid_prefix}_hdr_bg","type":"rectangle","x":0,"y":0,"w":W,"h":header_h,"background":"surface","radius":0},
        {"id":f"{pid_prefix}_hdr_title","type":"label","x":pad,"y":8,"w":420,"h":30,"text":f"[mdi:home-assistant] {title}","font_size":26,"align":"left","color":"text","background":"transparent"},
        {"id":f"{pid_prefix}_hdr_sub","type":"label","x":pad,"y":38,"w":520,"h":20,"text":subtitle,"font_size":13,"align":"left","color":"text_muted","background":"transparent"},
    ]
    pages = [("Climat","1"),("Énergie","2"),("Caméras","3")]
    pill_w, pill_h, total = 96, 34, len(pages)*96 + (len(pages)-1)*8
    sx = W - pad - total - 150
    for i,(name,pid) in enumerate(pages):
        active = str(active_page)==pid
        x = sx + i*(pill_w+8)
        items.append({"id":f"{pid_prefix}_nav_{pid}","type":"button","x":x,"y":15,"w":pill_w,"h":pill_h,"label":name,"background":"primary" if active else "surface2","label_color":"#0b1a22" if active else "text_dim","icon":"","radius":17,"action":{"type":"navigate","page":int(pid)}})
    return items

overlay = {"id":0,"label":"Overlay","widgets":[{"id":"clock","type":"clock","x":W-pad-140,"y":16,"w":140,"h":32,"font_size":22,"align":"right","color":"text","background":"transparent"}]}
rooms = [
    {"name":"Salon","temp":"sensor.bme280_temperature","hum":"sensor.bme280_humidity","light":"light.salon_3","light_name":"Salon 3","icon":"[mdi:sofa]"},
    {"name":"Chambre","temp":"sensor.bme280_temperature_2","hum":"sensor.bme280_humidity_2","light":"light.unuse","light_name":"Bureau","icon":"[mdi:bed]"},
    {"name":"Chambre bébé","temp":"sensor.sensor_chambre_bebe_bme280_temperature","hum":"sensor.sensor_chambre_bebe_bme280_humidity","light":"light.cuisine","light_name":"Cuisine","icon":"[mdi:baby-carriage]"},
    {"name":"Sous-sol","temp":"sensor.bme280_temperature_3","hum":"sensor.bme280_humidity_3","light":"light.salle_a_manger","light_name":"Salle à manger","icon":"[mdi:home-floor-b]"},
]
cols, rows = 2, 2
grid_top = header_h + pad
grid_h = H - grid_top - pad
card_w = (W - pad*2 - gap*(cols-1)) // cols
card_h = (grid_h - gap*(rows-1)) // rows
p1 = header("Climat & lumières", "Température, humidité et éclairage (données réelles)", 1, "p1")
for idx, room in enumerate(rooms):
    r,c = divmod(idx, cols)
    x = pad + c*(card_w+gap); y = grid_top + r*(card_h+gap); rid = f"r{idx+1}"
    p1 += [
        {"id":f"{rid}_bg","type":"rectangle","x":x,"y":y,"w":card_w,"h":card_h,"background":"surface","radius":16},
        {"id":f"{rid}_icon","type":"label","x":x+16,"y":y+12,"w":34,"h":34,"text":room['icon'],"font_size":28,"align":"left","color":"primary","background":"transparent"},
        {"id":f"{rid}_name","type":"label","x":x+56,"y":y+12,"w":card_w-200,"h":28,"text":room['name'],"font_size":22,"align":"left","color":"text","background":"transparent"},
        {"id":f"{rid}_temp_icon","type":"label","x":x+16,"y":y+58,"w":28,"h":28,"text":"[mdi:thermometer]","font_size":22,"align":"left","color":"warning","background":"transparent"},
        {"id":f"{rid}_temp","type":"label","x":x+46,"y":y+52,"w":150,"h":36,"entity":room['temp'],"text":"-- °C","format":"number","decimals":0,"suffix":" °C","font_size":30,"align":"left","color":"text","background":"transparent"},
        {"id":f"{rid}_temp_lbl","type":"label","x":x+46,"y":y+88,"w":120,"h":18,"text":"Température","font_size":12,"align":"left","color":"text_muted","background":"transparent"},
        {"id":f"{rid}_hum_icon","type":"label","x":x+card_w//2+10,"y":y+58,"w":28,"h":28,"text":"[mdi:water-percent]","font_size":22,"align":"left","color":"primary","background":"transparent"},
        {"id":f"{rid}_hum","type":"label","x":x+card_w//2+40,"y":y+52,"w":120,"h":36,"entity":room['hum'],"text":"-- %","format":"number","decimals":0,"suffix":" %","font_size":30,"align":"left","color":"text","background":"transparent"},
        {"id":f"{rid}_hum_lbl","type":"label","x":x+card_w//2+40,"y":y+88,"w":120,"h":18,"text":"Humidité","font_size":12,"align":"left","color":"text_muted","background":"transparent"},
        {"id":f"{rid}_light_lbl","type":"label","x":x+16,"y":y+card_h-64,"w":200,"h":20,"text":f"[mdi:lightbulb] {room['light_name']}","font_size":14,"align":"left","color":"text_dim","background":"transparent"},
        {"id":f"{rid}_switch","type":"switch","x":x+card_w-96,"y":y+12,"w":76,"h":38,"entity":room['light'],"on_value":"on","off_value":"off","color":"surface2","thumb_color":"text"},
        {"id":f"{rid}_bri","type":"slider","x":x+16,"y":y+card_h-40,"w":card_w-32,"h":26,"entity":room['light'],"value_attribute":"brightness","min":0,"max":255,"step":1,"color":"primary","background":"surface2","thumb_color":"text","action":{"type":"service","service":"light.turn_on","entity_id":room['light'],"data":{"brightness":"$value"}}},
    ]
page1 = {"id":1,"label":"Climat","widgets":p1}

p2 = header("Énergie", "Consommation électrique en temps réel", 2, "p2")
main_y = header_h + pad
big_w = (W - pad*3) // 2
big_h = 150 if H >= 700 else 136
small_y = main_y + big_h + gap
small_h = H - small_y - pad
small_w = (W - pad*2 - gap*2) // 3
p2 += [
    {"id":"pwr_bg","type":"rectangle","x":pad,"y":main_y,"w":big_w,"h":big_h,"background":"surface","radius":16},
    {"id":"pwr_icon","type":"label","x":pad+18,"y":main_y+14,"w":40,"h":40,"text":"[mdi:flash]","font_size":34,"align":"left","color":"warning","background":"transparent"},
    {"id":"pwr_title","type":"label","x":pad+64,"y":main_y+16,"w":260,"h":28,"text":"Puissance actuelle","font_size":20,"align":"left","color":"text_dim","background":"transparent"},
    {"id":"pwr_val","type":"label","x":pad+18,"y":main_y+56,"w":big_w-36,"h":52,"entity":"sensor.energy_meter_total_watts","text":"-- W","format":"number","decimals":0,"suffix":" W","font_size":46,"align":"left","color":"text","background":"transparent"},
    {"id":"pwr_sub","type":"label","x":pad+18,"y":main_y+108,"w":big_w-36,"h":20,"text":"Total maison (Energy Meter)","font_size":13,"align":"left","color":"text_muted","background":"transparent"},
    {"id":"pwr_bar","type":"bar","x":pad+18,"y":main_y+big_h-12,"w":big_w-36,"h":6,"entity":"sensor.energy_meter_total_watts","max":8000,"color":"warning","background":"surface2","radius":3,"thresholds":[{"above":5000,"color":"danger"},{"above":2000,"color":"warning"},{"default":True,"color":"primary"}]},
    {"id":"day_bg","type":"rectangle","x":pad*2+big_w,"y":main_y,"w":big_w,"h":big_h,"background":"surface","radius":16},
    {"id":"day_icon","type":"label","x":pad*2+big_w+18,"y":main_y+14,"w":40,"h":40,"text":"[mdi:counter]","font_size":34,"align":"left","color":"primary","background":"transparent"},
    {"id":"day_title","type":"label","x":pad*2+big_w+64,"y":main_y+16,"w":260,"h":28,"text":"Énergie totale","font_size":20,"align":"left","color":"text_dim","background":"transparent"},
    {"id":"day_val","type":"label","x":pad*2+big_w+18,"y":main_y+56,"w":big_w-36,"h":52,"entity":"sensor.electric_panel_energy_meter_total_monitored_consomation","text":"-- kWh","format":"number","decimals":0,"suffix":" kWh","font_size":44,"align":"left","color":"text","background":"transparent"},
    {"id":"day_sub","type":"label","x":pad*2+big_w+18,"y":main_y+108,"w":big_w-36,"h":20,"text":"Consommation totale monitorée","font_size":13,"align":"left","color":"text_muted","background":"transparent"},
]
metrics = [
    ("m_cost","[mdi:currency-usd]","Coût total","sensor.electric_panel_energy_meter_total_monitored_consomation_cost","-- $","number",2," $","warning"),
    ("m_month","[mdi:water-boiler]","Chauffe-eau","sensor.energy_meter_water_heater_watts","-- W","number",0," W","primary"),
    ("m_peak","[mdi:home-lightning-bolt]","Courant total","sensor.energy_meter_total_amps","-- A","number",1," A","danger"),
]
for i,(mid,icon,title,entity,placeholder,fmt,dec,suffix,color) in enumerate(metrics):
    x = pad + i*(small_w+gap); y = small_y
    p2 += [
        {"id":f"{mid}_bg","type":"rectangle","x":x,"y":y,"w":small_w,"h":small_h,"background":"surface","radius":16},
        {"id":f"{mid}_icon","type":"label","x":x+16,"y":y+14,"w":34,"h":34,"text":icon,"font_size":28,"align":"left","color":color,"background":"transparent"},
        {"id":f"{mid}_title","type":"label","x":x+54,"y":y+16,"w":small_w-70,"h":24,"text":title,"font_size":17,"align":"left","color":"text_dim","background":"transparent"},
        {"id":f"{mid}_val","type":"label","x":x+16,"y":y+54,"w":small_w-32,"h":44,"entity":entity,"text":placeholder,"format":fmt,"decimals":dec,"suffix":suffix,"font_size":34,"align":"left","color":"text","background":"transparent"},
    ]
page2 = {"id":2,"label":"Énergie","widgets":p2}

p3 = header("Caméras", "Flux caméras en direct", 3, "p3")
cams = [{"name":"Caméra 192.168.30.10","entity":"camera.192_168_30_10"},{"name":"Caméra 192.168.30.20","entity":"camera.192_168_30_20"}]
cam_top = header_h + pad
cam_area_h = H - cam_top - pad
cam_w = (W - pad*2 - gap) // 2
cam_h_each = cam_area_h
for idx, cam in enumerate(cams):
    x = pad + idx*(cam_w+gap); y = cam_top; cid = f"cam{idx+1}"
    p3 += [
        {"id":f"{cid}_frame","type":"rectangle","x":x,"y":y,"w":cam_w,"h":cam_h_each,"background":"surface2","radius":14},
        {"id":cid,"type":"camera","x":x+4,"y":y+4,"w":cam_w-8,"h":cam_h_each-8,"entity":cam['entity'],"label":cam['name'],"preview":"snapshot","refresh_interval":5,"fit":"cover","radius":10},
        {"id":f"{cid}_label_bg","type":"rectangle","x":x+14,"y":y+cam_h_each-38,"w":260,"h":28,"background":"#111418cc","radius":8},
        {"id":f"{cid}_label","type":"label","x":x+22,"y":y+cam_h_each-36,"w":244,"h":24,"text":f"[mdi:cctv] {cam['name']}","font_size":14,"align":"left","color":"text","background":"transparent"},
    ]
page3 = {"id":3,"label":"Caméras","widgets":p3}

config = {"version":"1.0","device":{"name":model.upper(),"canvas":{"width":W,"height":H},"default_page":1,"return_to_default":0,"ha_url":ha_url},"theme":theme,"pages":[overlay,page1,page2,page3]}
with open(path, 'w') as f:
    json.dump(config, f, indent=2)
PY

log "installing HAven files on $HOST"
TARBALL="/tmp/haven-install-$$.tar.gz"
tar -czf "$WORK/haven.tar.gz" -C "$WORK" --exclude='haven/devices/*.json' haven
rscp_put "$WORK/haven.tar.gz" "$TARBALL"
rsudo "set -e; mkdir -p /srv/haven; tar xzf $TARBALL -C /srv; chown -R $SSH_USER:$SSH_USER /srv/haven; rm -f $TARBALL"

CONFIG_PATH="/srv/haven/devices/$DEVICE.json"
if rsh test -f "$CONFIG_PATH"; then
  rscp_get "$CONFIG_PATH" "$WORK/existing-$DEVICE.json"
  BASE_CONFIG="$WORK/existing-$DEVICE.json"
  if [ "$FORCE" -eq 1 ]; then
    BASE_CONFIG="$WORK/haven/devices/$DEVICE.json"
    log "replacing $CONFIG_PATH with the generated layout (--force)"
  else
    log "updating $CONFIG_PATH (use --force to replace its layout)"
  fi
else
  log "creating $CONFIG_PATH"
fi
python3 - "$BASE_CONFIG" "$HA_URL" <<'PY'
import json, sys
path = sys.argv[1]
config = json.load(open(path))
config.setdefault('device', {})['ha_url'] = sys.argv[2]
config['device'].pop('ha_token', None)
with open(path, 'w') as f:
    json.dump(config, f, indent=2)
PY
rscp_put "$BASE_CONFIG" "$CONFIG_PATH"
rsudo chown "$SSH_USER:$SSH_USER" "$CONFIG_PATH"

cat > "$WORK/tsw-haven.service" <<EOF
[Unit]
Description=HAven static dashboard files
After=network.target

[Service]
Type=simple
User=$SSH_USER
ExecStart=/usr/bin/python3 -m http.server 8124 --bind $BIND --directory /srv/haven
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF
rscp_put "$WORK/tsw-haven.service" /tmp/tsw-haven.service
rsudo 'set -e; install -m 644 /tmp/tsw-haven.service /etc/systemd/system/tsw-haven.service; rm -f /tmp/tsw-haven.service; systemctl daemon-reload; systemctl enable --now tsw-haven; systemctl restart tsw-haven'

log "configuring browser kiosk for device $DEVICE"
KIOSK_URL="http://127.0.0.1:8124/index.html?device=$DEVICE"
if [ ! -d "$REPO_ROOT/kiosk" ]; then
  warn "local kiosk/ assets not found; configuring URL only on existing tsw-kiosk"
fi
if rscp_get /usr/local/bin/tsw-kiosk "$WORK/tsw-kiosk.current" 2>/dev/null; then
  python3 - "$WORK/tsw-kiosk.current" "$WORK/tsw-kiosk" "$KIOSK_URL" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
url = 'URL="' + sys.argv[3] + '"'
if re.search(r'^URL=.*$', src, re.M):
    src = re.sub(r'^URL=.*$', url, src, count=1, flags=re.M)
elif re.search(r'^PROFILE=.*$', src, re.M):
    src = re.sub(r'^PROFILE=.*$', url + '\nPROFILE=', src, count=1, flags=re.M)
else:
    src = src.rstrip('\n') + '\n' + url + '\n'
open(sys.argv[2], 'w').write(src)
PY
else
  python3 - "$REPO_ROOT/kiosk/tsw-kiosk" "$WORK/tsw-kiosk" "$KIOSK_URL" <<'PY'
import sys
src = open(sys.argv[1]).read()
open(sys.argv[2], 'w').write(src.replace('@KIOSK_URL@', sys.argv[3]))
PY
fi
rscp_put "$WORK/tsw-kiosk" /tmp/tsw-kiosk
if [ -d "$REPO_ROOT/kiosk" ]; then
  rscp_put "$REPO_ROOT/kiosk/kiosk.desktop" /tmp/kiosk.desktop
  rscp_put "$REPO_ROOT/kiosk/sddm.conf" /tmp/sddm.conf
  rscp_put "$REPO_ROOT/kiosk/10-tsw-modesetting.conf" /tmp/10-tsw-modesetting.conf
  rscp_put "$REPO_ROOT/kiosk/user.js" /tmp/user.js
fi
rsudo "set -e; \
  id -u $SSH_USER >/dev/null; \
  install -d -m 755 -o $SSH_USER -g $SSH_USER /home/$SSH_USER; \
  install -d -m 700 -o $SSH_USER -g $SSH_USER /home/$SSH_USER/.local/share/sddm; \
  test -e /usr/local/bin/tsw-kiosk.bak || cp -a /usr/local/bin/tsw-kiosk /usr/local/bin/tsw-kiosk.bak 2>/dev/null || true; \
  install -m 755 /tmp/tsw-kiosk /usr/local/bin/tsw-kiosk; \
  if [ -f /tmp/kiosk.desktop ]; then install -D -m 644 /tmp/kiosk.desktop /usr/share/xsessions/kiosk.desktop; fi; \
  if [ -f /tmp/10-tsw-modesetting.conf ]; then install -D -m 644 /tmp/10-tsw-modesetting.conf /etc/X11/xorg.conf.d/10-tsw-modesetting.conf; fi; \
  if [ -f /tmp/user.js ]; then install -D -m 644 /tmp/user.js /home/$SSH_USER/.mozilla/firefox/kiosk/user.js; chown -R $SSH_USER:$SSH_USER /home/$SSH_USER/.mozilla; fi; \
  if [ -f /tmp/sddm.conf ]; then mkdir -p /etc/sddm.conf.d; sed 's|@USER_NAME@|$SSH_USER|' /tmp/sddm.conf > /etc/sddm.conf.d/tsw.conf; chmod 644 /etc/sddm.conf.d/tsw.conf; fi; \
  chown $SSH_USER:$SSH_USER /home/$SSH_USER /home/$SSH_USER/.local /home/$SSH_USER/.local/share /home/$SSH_USER/.local/share/sddm; \
  rm -f /tmp/tsw-kiosk /tmp/kiosk.desktop /tmp/sddm.conf /tmp/10-tsw-modesetting.conf /tmp/user.js; \
  systemctl enable sddm >/dev/null 2>&1 || true"

restart_kiosk() {
  if [ "$NO_RESTART" -eq 1 ]; then
    log "skipping kiosk restart (--no-restart)"
    return
  fi
  rsudo systemctl restart sddm
  sleep 15
}

check_credentials() {
  rsh python3 - "$SSH_USER" <<'PY'
import glob, os, shutil, sqlite3, sys
user = sys.argv[1]
saved = False
for db in glob.glob('/home/' + user + '/.mozilla/firefox/kiosk/storage/default/http+++127.0.0.1+8124/ls/*.sqlite'):
    tmp = '/tmp/haven-ls-check.sqlite'
    shutil.copy(db, tmp)
    keys = {row[0] for row in sqlite3.connect(tmp).execute('select key from data')}
    os.remove(tmp)
    if 'haven_token' in keys:
        saved = True
print('credentials:', 'saved' if saved else 'missing')
PY
}

check_connection() {
  if rsh "ss -tnp | grep -F '$HA_HOST:$HA_PORT'" >/dev/null 2>&1; then
    log "HA connection established"
  else
    warn "no active HA connection; check the token or HA URL"
  fi
}

if [ -n "$TOKEN" ]; then
  log "provisioning token into the panel browser"
  python3 - "$BASE_CONFIG" "$WORK/provision.json" "$HA_URL" "$TOKEN" <<'PY'
import json, sys
config = json.load(open(sys.argv[1]))
config.setdefault('device', {})['ha_url'] = sys.argv[3]
config['device']['ha_token'] = sys.argv[4]
with open(sys.argv[2], 'w') as f:
    json.dump(config, f, indent=2)
PY
  rscp_put "$WORK/provision.json" "$CONFIG_PATH"
  rsudo chown "$SSH_USER:$SSH_USER" "$CONFIG_PATH"
  rm -f "$WORK/provision.json"
  restart_kiosk
  check_credentials
else
  restart_kiosk
  check_credentials || true
fi

check_connection
log "done: $MODEL (${WIDTH}x${HEIGHT}) -> $KIOSK_URL"
log "files: /srv/haven, config: $CONFIG_PATH, kiosk backup: /usr/local/bin/tsw-kiosk.bak"
