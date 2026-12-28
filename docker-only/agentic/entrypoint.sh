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
    if [[ -f /workflows/scripts/healthcheck.sh ]]; then
      bash /workflows/scripts/healthcheck.sh || true
    fi
    exec tail -f /dev/null
    ;;
  *)
    exec "$@"
    ;;
esac