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

From this directory, with sibling checkouts `proxmox-setup` and `mistral-workflows`:

```bash
chmod +x spawn_local_agent.sh
./spawn_local_agent.sh --ident local-dev
```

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

### Spawn flags

- `--ident` (required)
- `--env-file`, `--sa-key-file`, `--workflows-dir`, `--workload-file`
- `--detach` — background container
- `IMAGE_NAME` — override image tag (default `local-agentic:latest`)
- `MISTRAL_WORKFLOWS_ROOT` — if repos are not siblings of `proxmox-setup`