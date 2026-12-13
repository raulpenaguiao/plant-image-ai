#!/usr/bin/env bash
# Runs ON THE VPS (as root). Expects the new code to already be unpacked into
# $APP_DIR/plant-classifier-app (the workflow streams `git archive` there).
# Idempotent: creates the venv, installs deps, trains models once, (re)writes the
# systemd unit (this also replaces a retired/maintenance unit), restarts, verifies.
#
# Env:
#   APP_DIR   git checkout root (folder that contains plant-classifier-app/)   [required]
#   APP_USER  user the service runs as (default: owner of APP_DIR)
#   SERVICE   systemd unit name           (default: plant-classifier)
#   PORT      port the web page is served on (default: 8000)
#   BIND      address to listen on (default: 127.0.0.1; use 0.0.0.0 to serve domain:PORT directly)
#   RETRAIN   "1" to rebuild models even if they exist
set -euo pipefail

SERVICE="${SERVICE:-plant-classifier}"
PORT="${PORT:-8000}"
BIND="${BIND:-127.0.0.1}"
RETRAIN="${RETRAIN:-0}"
APP_DIR="${APP_DIR:?APP_DIR is required}"
UNIT="/etc/systemd/system/${SERVICE}.service"

[ "$(id -u)" -eq 0 ] || { echo "must run as root" >&2; exit 1; }
[[ "$SERVICE" =~ ^[A-Za-z0-9_.@-]+$ ]] || { echo "bad SERVICE: $SERVICE" >&2; exit 1; }
[[ "$BIND" =~ ^[0-9A-Fa-f.:]+$ ]] || { echo "bad BIND: $BIND" >&2; exit 1; }
[[ "$PORT" =~ ^[0-9]+$ ]] || { echo "bad PORT: $PORT" >&2; exit 1; }
[ -d "$APP_DIR/plant-classifier-app" ] || { echo "missing $APP_DIR/plant-classifier-app" >&2; exit 1; }
APP="$(cd "$APP_DIR/plant-classifier-app" && pwd)"
APP_USER="${APP_USER:-$(stat -c %U "$APP")}"
id "$APP_USER" >/dev/null 2>&1 || { echo "no such user: $APP_USER" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found" >&2; exit 1; }

as_app() { runuser -u "$APP_USER" -- "$@"; }

echo "==> Fixing ownership ($APP_USER)"
chown -R "$APP_USER":"$(id -gn "$APP_USER")" "$APP"
mkdir -p "$APP/models" "$APP/static/sample_images"
chown "$APP_USER": "$APP/models" "$APP/static" "$APP/static/sample_images"

echo "==> Python environment"
cd "$APP"
[ -x venv/bin/python ] || as_app python3 -m venv venv
as_app venv/bin/pip install --quiet --upgrade pip
as_app venv/bin/pip install --quiet -r requirements.txt

echo "==> Models"
if [ "$RETRAIN" = "1" ] || [ ! -f models/linear_probe.pkl ] || [ ! -f models/labels.json ]; then
  echo "Building models (downloads dataset, trains MLP, builds FAISS index)"
  as_app venv/bin/python scripts/prepare_data.py
else
  echo "Models present; skipping (set RETRAIN=1 to rebuild)"
fi

echo "==> Writing $UNIT"
rm -rf "/etc/systemd/system/${SERVICE}.service.d"
cat > "$UNIT" <<UNIT_EOF
[Unit]
Description=Plant Classifier
After=network.target

[Service]
User=${APP_USER}
WorkingDirectory=${APP}
ExecStart=${APP}/venv/bin/uvicorn app.main:app --host ${BIND} --port ${PORT}
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
UNIT_EOF
systemctl daemon-reload
systemctl enable "$SERVICE"
systemctl restart "$SERVICE"

echo "==> Verifying (model loading can take a while)"
for i in $(seq 1 60); do
  code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/" || true)"
  if [ "$code" = "200" ]; then echo "OK: app is up (HTTP 200)"; exit 0; fi
  sleep 3
done
echo "app did not become healthy on port ${PORT}" >&2
journalctl -u "$SERVICE" -n 50 --no-pager >&2 || true
exit 1
