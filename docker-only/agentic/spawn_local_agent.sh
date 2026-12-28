#!/usr/bin/env bash
# Start a local agentic container for one identity (--ident).
# Operator must create mistral-workflows/tmp/.env/<ident>.env (and optional SA JSON) before
# cron/mail workloads that need credentials.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROXMOX_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
IMAGE_NAME="${IMAGE_NAME:-local-agentic:latest}"
IDENT=""
ENV_FILE=""
SA_KEY_FILE=""
WORKFLOWS_DIR=""
WORKLOAD_FILE=""
DETACH=""

usage() {
  cat <<'EOF'
Usage: spawn_local_agent.sh --ident NAME [options]

Required:
  --ident NAME              Identity suffix for env files (e.g. local-dev)

Options:
  --env-file PATH           Env file (default: <workflows-repo>/tmp/.env/<ident>.env)
  --sa-key-file PATH        Google SA JSON (default: .../tmp/.env/<ident>-google-sa.json if present)
  --workflows-dir PATH      Mount source (default: mistral-workflows/containers/local-agent)
  --workload-file PATH      Optional extra env file mounted read-only
  --detach                  Run container in background (-d)
  -h, --help                This help

Secrets are never committed. Create tmp/.env/<ident>.env with MISTRAL_API_KEY before the
first spawn that runs cron or programmatic vibe. Without a key, use:
  docker run ... local-agentic:latest vibe-version

Lifecycle ramp-up email (optional): set EMAIL_TO_ON_START_AND_STOP (and SMTP_* or mounted
Google SA) in the same env file — no extra spawn flags. Docs: mistral-workflows devops/OPERATIONS.md
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ident) IDENT="$2"; shift 2 ;;
    --env-file) ENV_FILE="$2"; shift 2 ;;
    --sa-key-file) SA_KEY_FILE="$2"; shift 2 ;;
    --workflows-dir) WORKFLOWS_DIR="$2"; shift 2 ;;
    --workload-file) WORKLOAD_FILE="$2"; shift 2 ;;
    --detach) DETACH=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ -z "$IDENT" ]]; then
  echo "error: --ident is required" >&2
  usage >&2
  exit 2
fi

resolve_mistral_workflows_root() {
  if [[ -n "${MISTRAL_WORKFLOWS_ROOT:-}" ]]; then
    echo "$MISTRAL_WORKFLOWS_ROOT"
    return
  fi
  if [[ -d "$PROXMOX_ROOT/mistral-workflows" ]]; then
    echo "$PROXMOX_ROOT/mistral-workflows"
    return
  fi
  if [[ -d "$PROXMOX_ROOT/../mistral-workflows" ]]; then
    echo "$(cd "$PROXMOX_ROOT/../mistral-workflows" && pwd)"
    return
  fi
  echo "$PROXMOX_ROOT/mistral-workflows"
}

MW_ROOT="$(resolve_mistral_workflows_root)"
if [[ -z "$WORKFLOWS_DIR" ]]; then
  WORKFLOWS_DIR="$MW_ROOT/containers/local-agent"
fi

if [[ ! -d "$WORKFLOWS_DIR" ]]; then
  echo "error: workflows dir not found: $WORKFLOWS_DIR" >&2
  exit 1
fi

if [[ -z "$ENV_FILE" ]]; then
  ENV_FILE="$MW_ROOT/tmp/.env/${IDENT}.env"
fi

if [[ -z "$SA_KEY_FILE" ]]; then
  SA_KEY_FILE="$MW_ROOT/tmp/.env/${IDENT}-google-sa.json"
fi

CONTAINER_NAME="agentic-${IDENT}"

run_args=(run --rm --name "$CONTAINER_NAME")
if [[ -n "$DETACH" ]]; then
  run_args=(run -d --name "$CONTAINER_NAME")
fi

mount_ro() {
  local host_path="$1"
  local container_path="$2"
  if [[ -f "$host_path" ]]; then
    run_args+=(-v "${host_path}:${container_path}:ro")
    return 0
  fi
  return 1
}

run_args+=(
  -e "AGENT_IDENT=${IDENT}"
  -e "VIBE_AUTH_MECHANISM=${VIBE_AUTH_MECHANISM:-api_key}"
  -e "VIBE_HOME=/workflows/.vibe"
  -e "EMAIL_ALLOWLIST_FILE=/workflows/harness/email-allowlist.txt"
  -v "${WORKFLOWS_DIR}:/workflows:rw"
)

if [[ -f "$ENV_FILE" ]]; then
  run_args+=(--env-file "$ENV_FILE")
  mount_ro "$ENV_FILE" /run/secrets/agent.env || true
else
  echo "note: env file missing ($ENV_FILE); container starts without MISTRAL_API_KEY" >&2
  echo "      create it before cron or mail workloads." >&2
fi

if mount_ro "$SA_KEY_FILE" /run/secrets/google-sa.json; then
  run_args+=(-e "GOOGLE_APPLICATION_CREDENTIALS=/run/secrets/google-sa.json")
fi

if [[ -n "$WORKLOAD_FILE" ]]; then
  if [[ ! -f "$WORKLOAD_FILE" ]]; then
    echo "error: workload file not found: $WORKLOAD_FILE" >&2
    exit 1
  fi
  run_args+=(-v "${WORKLOAD_FILE}:/run/secrets/workload.env:ro" --env-file /run/secrets/workload.env)
fi

run_args+=("$IMAGE_NAME" supervisor)

echo "docker ${run_args[*]}" >&2
exec docker "${run_args[@]}"