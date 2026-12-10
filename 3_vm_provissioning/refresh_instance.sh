#!/usr/bin/env bash
# Refresh the generated files of an existing rocklog-vlic instance on a Proxmox app VM: compose.yml, deploy.sh,
# backup.sh and import-legacy.sh from the current ../lib/vlic_instance.sh. .env and the data stay untouched; the running container too
# (a changed compose.yml takes effect with the next `docker compose up -d`).
#
# Usage: ./refresh_instance.sh <vm_ip> <instance>
# On a single public host: . ../lib/vlic_instance.sh && refresh_vlic_compose /var/vlic/instances/<instance>

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/vlic_instance.sh
. "$SCRIPT_DIR/../lib/vlic_instance.sh"

if [ $# -ne 2 ]; then
    sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'
    exit 1
fi
IP=$1 INSTANCE=$2
DIR=/var/vlic/instances/$INSTANCE

ssh "root@$IP" "test -f $DIR/.env" || { echo "$DIR is no vlic instance on $IP (no .env)" >&2; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
render_vlic_compose > "$work/compose.yml"
render_vlic_deploy > "$work/deploy.sh" && chmod 755 "$work/deploy.sh"
render_vlic_backup > "$work/backup.sh" && chmod 755 "$work/backup.sh"
render_vlic_import_legacy > "$work/import-legacy.sh" && chmod 755 "$work/import-legacy.sh"
scp -pq "$work/compose.yml" "$work/deploy.sh" "$work/backup.sh" "$work/import-legacy.sh" "root@$IP:$DIR/"
echo "✓ refreshed compose.yml, deploy.sh, backup.sh, import-legacy.sh of $INSTANCE on $IP:$DIR"
echo "  compose.yml changed? it applies with: ssh root@$IP 'cd $DIR && docker compose up -d'"
