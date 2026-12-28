#!/usr/bin/env bash
set -euo pipefail

VIBE_BIN="/home/agent/.local/bin/vibe"
AGENT_USER=agent

export VIBE_HOME="${VIBE_HOME:-/workflows/.vibe}"

start_cron_if_configured() {
  if [[ -f /workflows/cron/agent.crontab ]]; then
    crontab -u "$AGENT_USER" /workflows/cron/agent.crontab
    cron
  fi
}

run_as_agent() {
  if [[ "$(id -un)" == "$AGENT_USER" ]]; then
    "$@"
  else
    gosu "$AGENT_USER" "$@"
  fi
}

notify_lifecycle_if_configured() {
  local phase="$1"
  if [[ -z "${EMAIL_TO_ON_START_AND_STOP:-}" ]]; then
    return 0
  fi
  if [[ ! -f /workflows/scripts/notify-lifecycle.sh ]]; then
    echo "note: EMAIL_TO_ON_START_AND_STOP set but notify-lifecycle.sh not mounted" >&2
    return 0
  fi
  bash /workflows/scripts/notify-lifecycle.sh "$phase" || \
    echo "note: notify-lifecycle ${phase} failed (non-fatal)" >&2
}

run_supervisor_idle() {
  local notify_stop_sent=0
  on_supervisor_exit() {
    if [[ "$notify_stop_sent" -eq 1 ]]; then
      return 0
    fi
    notify_stop_sent=1
    notify_lifecycle_if_configured stop || true
  }

  trap on_supervisor_exit EXIT INT TERM

if [[ -f /workflows/scripts/healthcheck.sh ]]; then
  bash /workflows/scripts/healthcheck.sh || true
fi
notify_lifecycle_if_configured start

tail -f /dev/null &
tail_pid=$!
trap 'kill -TERM "$tail_pid" 2>/dev/null; wait "$tail_pid" 2>/dev/null || true; on_supervisor_exit' INT TERM

wait "$tail_pid"
on_supervisor_exit
}

case "${1:-idle}" in
  vibe-version)
    run_as_agent "$VIBE_BIN" --version
    ;;
  cron-agent)
    shift
    run_as_agent /workflows/cron/run-agent-cron.sh "$@"
    ;;
  healthcheck)
    if [[ -f /workflows/scripts/healthcheck.sh ]]; then
      exec bash /workflows/scripts/healthcheck.sh
    fi
    echo "error: /workflows/scripts/healthcheck.sh not mounted" >&2
    exit 1
    ;;
  idle|supervisor)
    mkdir -p "$VIBE_HOME"
    chown -R "$AGENT_USER:$AGENT_USER" "$VIBE_HOME" 2>/dev/null || true
    if [[ "$(id -u)" -eq 0 ]]; then
      start_cron_if_configured
    fi
    run_supervisor_idle
    ;;
  *)
    exec "$@"
    ;;
esac