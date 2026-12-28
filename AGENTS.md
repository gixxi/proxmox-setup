# proxmox-setup (agent project)

This repo holds **Docker/LXC/Proxmox host automation** and the **local-agentic image** under `docker-only/agentic/`.

## Tickets and plans

- Follow [design/rules/TICKET_HOW_TO.mdc](./design/rules/TICKET_HOW_TO.mdc) (same structure as mistral-workflows).
- Plans under [design/plans/](./design/plans/); tickets only from plan **Ticket breakdown** tables.
- Cursor: [.cursor/rules/tickets-from-plans.mdc](./.cursor/rules/tickets-from-plans.mdc)

## Stack orchestration and runbooks

For repo boundaries, operator runbooks, harness, and OPTIONS updates, use the **canonical hub** in mistral-workflows:

**[mistral-workflows/AGENTS.md](https://github.com/lambdaroyal/mistral-workflows/blob/main/AGENTS.md)**

Short host slice: [devops/OPERATIONS.md](./devops/OPERATIONS.md)