#!/usr/bin/env bash
# Runs ON THE VPS as the unprivileged deploy user. After new models were unpacked, restart the app
# if it is already deployed (venv exists); otherwise the next release_* deploy will pick them up.
# Env: APP_DIR [required], SERVICE (plant-classifier), PORT (8000), BIND (127.0.0.1)
set -euo pipefail
SERVICE="${SERVICE:-plant-classifier}"; PORT="${PORT:-8000}"; BIND="${BIND:-127.0.0.1}"
APP_DIR="${APP_DIR:?APP_DIR is required}"
[[ "$SERVICE" =~ ^[A-Za-z0-9_.@-]+$ && "$PORT" =~ ^[0-9]+$ && "$BIND" =~ ^[0-9A-Fa-f.:]+$ ]] || { echo "bad env" >&2; exit 1; }
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SRC/common.sh"
APP="$(cd "$APP_DIR/plant-classifier-app" && pwd)"
for f in linear_probe.pkl labels.json faiss.index faiss_meta.json; do
  [ -s "$APP/models/$f" ] || { echo "models/$f missing after upload" >&2; exit 1; }
done
if [ ! -x "$APP/venv/bin/uvicorn" ]; then
  echo "Models installed. The app is not deployed yet: push a release_YYMMDD tag next."
  exit 0
fi
svc_start "$APP" "" "$APP/venv/bin/uvicorn" app.main:app --host "$BIND" --port "$PORT"
for i in $(seq 1 60); do
  [ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/" || true)" = "200" ] && { echo "OK: app restarted with the new models"; exit 0; }
  sleep 3
done
echo "app did not become healthy" >&2; svc_logs >&2; exit 1
