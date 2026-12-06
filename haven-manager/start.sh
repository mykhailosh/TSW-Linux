#!/bin/sh
set -eu

DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
cd "$DIR"

HOST="${HAVEN_MANAGER_HOST:-127.0.0.1}"
PORT="${HAVEN_MANAGER_PORT:-8095}"

echo "Starting HAven Manager at http://${HOST}:${PORT}"
exec python3 app.py
