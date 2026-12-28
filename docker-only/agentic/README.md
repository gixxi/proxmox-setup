# Local agentic Docker image

Non-root image with the [Mistral Vibe CLI](https://docs.mistral.ai/vibe/code/cli), cron, and common shell tools. Workflow harness mounts from `mistral-workflows/containers/local-agent`.

## Build

```bash
cd docker-only/agentic
docker build -t local-agentic:latest .
# Optional Gmail/gcloud tooling:
docker build --build-arg INSTALL_GCLOUD=1 -t local-agentic:gcloud .
```

## Smoke test (no API key)

```bash
docker run --rm local-agentic:latest vibe-version
```

## Spawn (operator host)

`spawn_local_agent.sh` resolves `mistral-workflows` automatically:

1. `$MISTRAL_WORKFLOWS_ROOT` if set
2. `<proxmox-setup>/mistral-workflows` (nested checkout)
3. sibling `<parent>/mistral-workflows`

**Christian (macOS)** — nested layout:

```bash
cd /Users/gix/development/proxmox-setup/docker-only/agentic
# or: cd ~/develop/proxmox-setup/docker-only/agentic
chmod +x spawn_local_agent.sh
./spawn_local_agent.sh --ident local-dev --detach
```

With secrets (create under nested `mistral-workflows/tmp/.env/` first):

```bash
./spawn_local_agent.sh --ident local-dev --detach \
  --env-file /Users/gix/development/proxmox-setup/mistral-workflows/tmp/.env/local-dev.env \
  --sa-key-file /Users/gix/development/proxmox-setup/mistral-workflows/tmp/.env/local-dev-google-sa.json
```

Sibling layout (`~/develop/mistral-workflows` next to `~/develop/proxmox-setup`) needs no `--env-file` overrides when `local-dev.env` exists in the default paths.

After start, logs show the **healthcheck** block (Mistral key presence, optional API ping, GCP mount, cron file). When `EMAIL_TO_ON_START_AND_STOP` is set in the env file, supervisor mode also sends lifecycle **start** mail after healthcheck and **stop** mail on shutdown.
Manual check: `docker exec agentic-local-dev /usr/local/bin/entrypoint.sh healthcheck`

### Secret files (not in git)

Create on the operator machine **before the first spawn that runs cron or programmatic `vibe`**:

| File | Contents |
|------|----------|
| `mistral-workflows/tmp/.env/<ident>.env` | `MISTRAL_API_KEY` (and other non-secret config names as needed) |
| `mistral-workflows/tmp/.env/<ident>-google-sa.json` | Gmail/service-account key when mail tools are enabled |

Install-only builds and `vibe-version` do not need these files. `spawn_local_agent.sh` prints a note and still starts the container if the env file is missing.

### Environment names (values only at runtime)

- `MISTRAL_API_KEY`
- `VIBE_AUTH_MECHANISM` (image default: `api_key`)
- `VIBE_HOME` (set to `/workflows/.vibe` by spawn script)
- `GOOGLE_APPLICATION_CREDENTIALS` (when SA JSON is mounted)
- `AGENT_IDENT`
- `EMAIL_ALLOWLIST_FILE`
- `EMAIL_TO_ON_START_AND_STOP` (comma-separated; in `tmp/.env/<ident>.env`)
- `EMAIL_NOTIFY_TRANSPORT`, `SMTP_*`, `GMAIL_DELEGATED_USER` — see mistral-workflows `devops/OPERATIONS.md`

### Spawn flags

- `--ident` (required)
- `--env-file`, `--sa-key-file`, `--workflows-dir`, `--workload-file`
- `--detach` — background container
- `IMAGE_NAME` — override image tag (default `local-agentic:latest`)
- `MISTRAL_WORKFLOWS_ROOT` — override auto-detection
- Container CMD `healthcheck` — run `/workflows/scripts/healthcheck.sh` without starting supervisor