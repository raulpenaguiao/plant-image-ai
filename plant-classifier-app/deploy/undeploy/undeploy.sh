#!/usr/bin/env bash
# Runs ON THE VPS as the unprivileged deploy user (NO sudo/root needed).
# Replaces the app with a static "no longer maintained" page and deletes the large
# training data, runtime models, virtualenv and caches.
#
# Env:
#   SERVICE   service name   (default: plant-classifier)
#   APP_DIR   folder containing plant-classifier-app/ (default: unset -> only caches are cleaned)
#   PORT      port the web page is served on (default: 8000)
#   BIND      listen address (default: 127.0.0.1)
set -euo pipefail

SERVICE="${SERVICE:-plant-classifier}"
APP_DIR="${APP_DIR:-}"
PORT="${PORT:-8000}"
BIND="${BIND:-127.0.0.1}"

[[ "$SERVICE" =~ ^[A-Za-z0-9_.@-]+$ ]] || { echo "bad SERVICE: $SERVICE" >&2; exit 1; }
[[ "$BIND" =~ ^[0-9A-Fa-f.:]+$ ]] || { echo "bad BIND: $BIND" >&2; exit 1; }
[[ "$PORT" =~ ^[0-9]+$ ]] || { echo "bad PORT: $PORT" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found on VPS" >&2; exit 1; }

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SRC/common.sh"
DEST="$HOME/.local/share/${SERVICE}-maintenance"

echo "==> Installing maintenance page to $DEST"
install -d -m 755 "$DEST"
install -m 644 "$SRC/index.html" "$DEST/index.html"
install -m 644 "$SRC/server.py" "$DEST/server.py"

echo "==> Replacing the app with the maintenance page"
svc_start "$DEST" "HOST=${BIND} PORT=${PORT}" "$(command -v python3)" -I "$DEST/server.py"

echo "==> Deleting training data and runtime models"
safe_rm() {
  local p="$1"
  if [ -z "$p" ] || [ "$p" = "/" ] || [ "${#p}" -lt 8 ]; then
    echo "refusing to delete '$p'" >&2; return 0
  fi
  if [ -e "$p" ]; then du -sh "$p" 2>/dev/null || true; rm -rf -- "$p"; fi
}

if [ -n "$APP_DIR" ] && [ -d "$APP_DIR" ]; then
  APP_DIR="$(cd "$APP_DIR" && pwd)"
  if [ -d "$APP_DIR/plant-classifier-app" ]; then APP_DIR="$APP_DIR/plant-classifier-app"; fi
  safe_rm "$APP_DIR/models"
  safe_rm "$APP_DIR/static/sample_images"
  safe_rm "$APP_DIR/venv"
  safe_rm "$APP_DIR/.venv"
  safe_rm "$APP_DIR/data/raw"
  safe_rm "$APP_DIR/data/dataset"
else
  echo "APP_DIR not set or missing; skipping app-directory cleanup"
fi
safe_rm "$HOME/.cache/huggingface"
safe_rm "$HOME/.cache/torch"
safe_rm "$HOME/.cache/open_clip"
safe_rm "$HOME/.cache/pip"

echo "==> Verifying"
for i in 1 2 3 4 5 6 7 8 9 10; do
  body="$(mktemp)"
  code="$(curl -s -o "$body" -w '%{http_code}' "http://127.0.0.1:${PORT}/" || true)"
  if [ "$code" = "410" ] && grep -q "no longer maintained" "$body"; then
    rm -f "$body"; echo "OK: maintenance page is live (HTTP 410)"; exit 0
  fi
  rm -f "$body"; sleep 1
done
echo "maintenance page did not come up on port ${PORT} (is another process holding it?)" >&2
svc_logs >&2
exit 1
