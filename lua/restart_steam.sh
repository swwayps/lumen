#!/usr/bin/env bash
# Restart Steam through the slsteam-moon launcher while surviving Steam's exit.
set -u

CHECK_ONLY="${1:-}"

# Steam's runtime variables can break system utilities and must not leak into
# the fresh client process.
unset LD_LIBRARY_PATH LD_PRELOAD LD_AUDIT STEAM_RUNTIME_LIBRARY_PATH STEAM_ZENITY

# Serialize helpers from every Lumen/UI context. flock releases automatically
# if the helper exits unexpectedly; mkdir is a fallback for minimal systems.
if [ "$CHECK_ONLY" != "--check" ] && [ -z "${SLS_RESTART_DRYRUN:-}" ]; then
  lock_base="${XDG_RUNTIME_DIR:-/tmp}"
  [ -d "$lock_base" ] || lock_base="/tmp"
  lock_file="$lock_base/lumen-restart-${UID:-$(id -u)}.lock"
  if command -v flock >/dev/null 2>&1; then
    exec 9>"$lock_file" || exit 1
    flock -n 9 || exit 0
  else
    lock_dir="${lock_file}.d"
    mkdir "$lock_dir" 2>/dev/null || exit 0
    trap 'rmdir "$lock_dir" 2>/dev/null || true' EXIT HUP INT TERM
  fi
fi

# Game Mode sessions supervise Steam with a user service. Restarting that
# service is safer than fighting its process supervisor.
if command -v systemctl >/dev/null 2>&1; then
  : "${XDG_RUNTIME_DIR:=/run/user/$(id -u)}"
  export XDG_RUNTIME_DIR

  if systemctl --user is-active --quiet steam-launcher.service 2>/dev/null; then
    if [ "$CHECK_ONLY" = "--check" ]; then exit 0; fi
    if [ -n "${SLS_RESTART_DRYRUN:-}" ]; then
      echo "unit:steam-launcher.service"
      exit 0
    fi
    setsid nohup systemctl --user restart steam-launcher.service 9>&- \
      </dev/null >/dev/null 2>&1 &
    exit 0
  fi

  gs_unit="$(
    systemctl --user list-units --type=service --state=active \
      --plain --no-legend 'gamescope-session*' 2>/dev/null \
      | awk '{print $1}' | head -n1
  )"
  if [ -n "${gs_unit:-}" ]; then
    if [ "$CHECK_ONLY" = "--check" ]; then exit 0; fi
    if [ -n "${SLS_RESTART_DRYRUN:-}" ]; then
      echo "unit:$gs_unit"
      exit 0
    fi
    setsid nohup systemctl --user restart "$gs_unit" 9>&- \
      </dev/null >/dev/null 2>&1 &
    exit 0
  fi
fi

# Desktop sessions require the slsteam-moon wrapper. Never close Steam when the
# only relaunch option would omit SLSsteam/Lumen injection.
LAUNCHER="$HOME/.local/share/SLSsteam/path/steam"
if [ ! -x "$LAUNCHER" ]; then
  if [ -n "${SLS_RESTART_DRYRUN:-}" ]; then echo "desktop:none"; fi
  exit 1
fi
if [ "$CHECK_ONLY" = "--check" ]; then exit 0; fi

if [ -n "${SLS_RESTART_DRYRUN:-}" ]; then
  echo "desktop:$LAUNCHER"
  exit 0
fi

# Steam's normal exit path performs a user-initiated account logoff. Relaunching
# from the same desktop session then leaves this client at SharedJSContext and
# it never calls LogOn(). Flush pending writes first, request a normal client
# shutdown, and use the bootstrapper's Shutdown record as the clean-exit
# evidence. If TERM does not produce that evidence within the grace window,
# preserve the old authenticated-session fallback and escalate to KILL.
sync

resolve_bootstrap_log() {
  local steam_root
  for steam_root in \
    "$HOME/.steam/steam" \
    "$HOME/.local/share/Steam" \
    "$HOME/.steam/debian-installation"; do
    if [ -f "$steam_root/logs/bootstrap_log.txt" ]; then
      printf '%s\n' "$steam_root/logs/bootstrap_log.txt"
      return 0
    fi
  done
  return 1
}

BOOTSTRAP_LOG="$(resolve_bootstrap_log 2>/dev/null || true)"
bootstrap_offset=0
if [ -f "$BOOTSTRAP_LOG" ]; then
  bootstrap_offset="$(wc -c <"$BOOTSTRAP_LOG" 2>/dev/null || printf '0')"
fi

restart_outcome="already-gone"
if pgrep -x steam >/dev/null 2>&1; then
  restart_outcome="escalated"
  pkill -TERM -x steam >/dev/null 2>&1 || true

  grace="${SLS_RESTART_GRACE_SECS:-15}"
  case "$grace" in
    ''|*[!0-9]*) grace=15 ;;
  esac
  polls=$((grace * 5))
  if [ "$polls" -gt 0 ]; then
    for _ in $(seq 1 "$polls"); do
      bootstrap_size=0
      if [ -f "$BOOTSTRAP_LOG" ]; then
        bootstrap_size="$(wc -c <"$BOOTSTRAP_LOG" 2>/dev/null || printf '0')"
      fi
      if [ "$bootstrap_size" -gt "$bootstrap_offset" ] \
          && tail -c "+$((bootstrap_offset + 1))" "$BOOTSTRAP_LOG" 2>/dev/null \
          | grep -q 'Shutdown'; then
        restart_outcome="clean"
      fi
      if ! pgrep -x steam >/dev/null 2>&1; then
        [ "$restart_outcome" = "escalated" ] && restart_outcome="already-gone"
        break
      fi
      sleep 0.2
    done
  fi

  if pgrep -x steam >/dev/null 2>&1; then
    pkill -KILL -x steam >/dev/null 2>&1 || true
    restart_outcome="escalated"
  fi
fi

restart_state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/slsteam-moon"
mkdir -p "$restart_state_dir" 2>/dev/null || true
printf '%s %s\n' "$(date '+%F %T' 2>/dev/null || printf unknown)" \
  "$restart_outcome" >>"$restart_state_dir/restart.log" 2>/dev/null || true

# Only the Steam client and its webhelper gate a relaunch (Steam's single-instance
# IPC endpoint belongs to them). `steam.sh` is the parent wrapper and `srt-logger`
# helpers are reparented to init; waiting on or aborting over either caused
# restarts to stall or fail outright.
client_alive() {
  pgrep -x steam >/dev/null 2>&1 && return 0
  pgrep -x steamwebhelper >/dev/null 2>&1 && return 0
  return 1
}

# Wait briefly for steamwebhelper children to finish tearing down after steam exits.
for _ in $(seq 1 30); do
  client_alive || break
  sleep 0.1
done

if pgrep -x steamwebhelper >/dev/null 2>&1; then
  pkill -TERM -x steamwebhelper >/dev/null 2>&1 || true
  for _ in $(seq 1 20); do
    client_alive || break
    sleep 0.1
  done
fi

if pgrep -x steamwebhelper >/dev/null 2>&1; then
  pkill -KILL -x steamwebhelper >/dev/null 2>&1 || true
  for _ in $(seq 1 20); do
    client_alive || break
    sleep 0.1
  done
fi

if client_alive; then
  printf '%s %s\n' "$(date '+%F %T' 2>/dev/null || printf unknown)" \
    "failed" >>"$restart_state_dir/restart.log" 2>/dev/null || true
  exit 1
fi

# Brief settle so exiting IPC sockets/pipes are reaped before relaunch.
settle="${SLS_RESTART_SETTLE_SECS:-0.5}"
sleep "$settle"

launch_detached() {
  local runtime_dir="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
  if [ -S "$runtime_dir/bus" ] && command -v systemd-run >/dev/null 2>&1; then
    local -a env_args=()
    [ -n "${DISPLAY:-}" ] && env_args+=(--setenv="DISPLAY=$DISPLAY")
    [ -n "${WAYLAND_DISPLAY:-}" ] && env_args+=(--setenv="WAYLAND_DISPLAY=$WAYLAND_DISPLAY")
    [ -n "${XDG_SESSION_TYPE:-}" ] && env_args+=(--setenv="XDG_SESSION_TYPE=$XDG_SESSION_TYPE")
    [ -n "${XAUTHORITY:-}" ] && env_args+=(--setenv="XAUTHORITY=$XAUTHORITY")
    if systemd-run --user --collect --quiet \
        --working-directory="$HOME" \
        "${env_args[@]}" \
        -- "$LAUNCHER" 9>&- </dev/null >/dev/null 2>&1; then
      return 0
    fi
  fi
  cd "$HOME" || return 1
  nohup "$LAUNCHER" 9>&- </dev/null >/dev/null 2>&1 &
}

launch_detached || exit 1
exit 0
