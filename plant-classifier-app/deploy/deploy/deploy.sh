#!/usr/bin/env bash
# Runs ON THE VPS as the unprivileged deploy user (NO sudo/root needed).
# Expects the new code already unpacked into $APP_DIR/plant-classifier-app (the workflow streams it).
# Idempotent: venv, requirements, models (only if missing), per-user service, restart, health check.
#
# Env:
#   APP_DIR   folder that contains plant-classifier-app/ (must be writable by this user)  [required]
#   SERVICE   service name                  (default: plant-classifier)
#   PORT      port the web page is served on (default: 8000; must be > 1024 without root)
#   BIND      listen address (default: 127.0.0.1; 0.0.0.0 to serve domain:PORT directly)
#   RETRAIN   "1" to rebuild models even if they exist
set -euo pipefail

SERVICE="${SERVICE:-plant-classifier}"
PORT="${PORT:-8000}"
BIND="${BIND:-127.0.0.1}"
RETRAIN="${RETRAIN:-0}"
APP_DIR="${APP_DIR:?APP_DIR is required}"

[[ "$SERVICE" =~ ^[A-Za-z0-9_.@-]+$ ]] || { echo "bad SERVICE: $SERVICE" >&2; exit 1; }
[[ "$BIND" =~ ^[0-9A-Fa-f.:]+$ ]] || { echo "bad BIND: $BIND" >&2; exit 1; }
[[ "$PORT" =~ ^[0-9]+$ ]] || { echo "bad PORT: $PORT" >&2; exit 1; }
[ "$PORT" -gt 1024 ] || [ "$(id -u)" -eq 0 ] || { echo "PORT $PORT needs root; choose a port above 1024" >&2; exit 1; }
[ -d "$APP_DIR/plant-classifier-app" ] || { echo "missing $APP_DIR/plant-classifier-app" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found" >&2; exit 1; }

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SRC/common.sh"
APP="$(cd "$APP_DIR/plant-classifier-app" && pwd)"
cd "$APP"
mkdir -p models static/sample_images

echo "==> Python environment"
[ -x venv/bin/python ] || python3 -m venv venv
venv/bin/pip install --quiet --upgrade pip
venv/bin/pip install --quiet -r requirements.txt

echo "==> Models"
if [ "$RETRAIN" = "1" ] || [ ! -f models/linear_probe.pkl ] || [ ! -f models/labels.json ]; then
  echo "Building models (downloads dataset, trains MLP, builds FAISS index)"
  venv/bin/python scripts/prepare_data.py
else
  echo "Models present; skipping (set RETRAIN=1 to rebuild)"
fi

echo "==> (Re)starting service"
svc_start "$APP" "" "$APP/venv/bin/uvicorn" app.main:app --host "$BIND" --port "$PORT"

echo "==> Verifying (model loading can take a while)"
for i in $(seq 1 60); do
  code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/" || true)"
  if [ "$code" = "200" ]; then echo "OK: app is up (HTTP 200)"; exit 0; fi
  sleep 3
done
echo "app did not become healthy on port ${PORT} (is another process holding it?)" >&2
svc_logs >&2
exit 1
