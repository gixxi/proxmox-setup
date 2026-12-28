# Operations — host image slice

Full operator procedures (sibling checkouts, secrets, harness, logs, cron) live in **mistral-workflows**:

**[mistral-workflows/devops/OPERATIONS.md](https://github.com/lambdaroyal/mistral-workflows/blob/main/devops/OPERATIONS.md)**

This file covers only what ships from **proxmox-setup**.

## Docker image build

```bash
cd docker-only/agentic
docker build -t local-agentic:latest .
# Optional Gmail/gcloud tooling in image:
docker build --build-arg INSTALL_GCLOUD=1 -t local-agentic:gcloud .
```

See [docker-only/agentic/README.md](../docker-only/agentic/README.md).

## Spawn script

```bash
cd docker-only/agentic
./spawn_local_agent.sh --ident local-dev --detach
```

Resolves `mistral-workflows` automatically (env `MISTRAL_WORKFLOWS_ROOT`, nested checkout, or `../mistral-workflows`). Mounts `containers/local-agent` from that repo.

Spawn flags and env contract: **[mistral-workflows/devops/OPTIONS.md](https://github.com/lambdaroyal/mistral-workflows/blob/main/devops/OPTIONS.md)**.

## Entrypoint and healthcheck

Image entrypoint: `docker-only/agentic/entrypoint.sh`.

- Default mode: `supervisor` — optional cron if harness includes `cron/agent.crontab`; runs mounted `scripts/healthcheck.sh` on startup; then idles.
- Operator re-check: `docker exec agentic-<ident> /usr/local/bin/entrypoint.sh healthcheck`

Startup healthcheck in supervisor mode and dedicated `healthcheck` subcommand: [PR #10](https://github.com/gixxi/proxmox-setup/pull/10).