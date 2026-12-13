# Sourced by deploy.sh / undeploy.sh. Runs as an UNPRIVILEGED user (no sudo).
# Keeps the app running as a per-user service:
#   1. systemd --user  (survives reboot if an admin once ran `loginctl enable-linger <user>`)
#   2. fallback: background process + pidfile + crontab @reboot
# Needs: SERVICE

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/${SERVICE}"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
UNIT="$UNIT_DIR/${SERVICE}.service"
mkdir -p "$STATE_DIR"

if [ -z "${XDG_RUNTIME_DIR:-}" ] && [ -d "/run/user/$(id -u)" ]; then
  export XDG_RUNTIME_DIR="/run/user/$(id -u)"
fi

have_user_systemd() { command -v systemctl >/dev/null && systemctl --user show-environment >/dev/null 2>&1; }

cron_remove() {
  command -v crontab >/dev/null || return 0
  { crontab -l 2>/dev/null || true; } | grep -v "# ${SERVICE}\$" | crontab - 2>/dev/null || true
}

svc_stop() {
  if have_user_systemd; then systemctl --user stop "$SERVICE" 2>/dev/null || true; fi
  if [ -f "$STATE_DIR/pid" ]; then
    pid="$(cat "$STATE_DIR/pid" 2>/dev/null || true)"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
      for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
      kill -9 "$pid" 2>/dev/null || true
    fi
    rm -f "$STATE_DIR/pid"
  fi
}

# svc_start WORKDIR "VAR=val VAR2=val" cmd args...
svc_start() {
  local workdir="$1" envs="$2"; shift 2
  svc_stop
  cron_remove
  if have_user_systemd; then
    mkdir -p "$UNIT_DIR"
    {
      echo "[Unit]"; echo "Description=${SERVICE}"; echo "After=network.target"; echo
      echo "[Service]"; echo "WorkingDirectory=${workdir}"
      for kv in $envs; do echo "Environment=${kv}"; done
      echo "ExecStart=$*"; echo "Restart=always"; echo "RestartSec=3"; echo
      echo "[Install]"; echo "WantedBy=default.target"
    } > "$UNIT"
    systemctl --user daemon-reload
    systemctl --user enable "$SERVICE" >/dev/null 2>&1 || true
    systemctl --user restart "$SERVICE"
    SVC_MODE="systemd --user"
    if [ "$(loginctl show-user "$(id -un)" -p Linger --value 2>/dev/null || echo no)" != "yes" ]; then
      echo "::warning::lingering is off: the service stops when '$(id -un)' has no login session and won't start after a reboot. One-time fix by an admin: sudo loginctl enable-linger $(id -un)"
    fi
  else
    rm -f "$UNIT"
    (
      cd "$workdir"
      env $envs setsid nohup "$@" >>"$STATE_DIR/log" 2>&1 < /dev/null &
      echo $! > "$STATE_DIR/pid"
    )
    SVC_MODE="background process"
    if command -v crontab >/dev/null; then
      { crontab -l 2>/dev/null || true
        echo "@reboot cd ${workdir} && env ${envs} $* >>${STATE_DIR}/log 2>&1 # ${SERVICE}"
      } | crontab -
      echo "systemd --user unavailable; using a background process + crontab @reboot"
    else
      echo "::warning::no systemd --user and no crontab: the app will not restart after a reboot"
    fi
  fi
  echo "Service mode: $SVC_MODE"
}

svc_logs() {
  if have_user_systemd; then journalctl --user -u "$SERVICE" -n 50 --no-pager 2>&1 || true
  else tail -n 50 "$STATE_DIR/log" 2>/dev/null || true; fi
}
