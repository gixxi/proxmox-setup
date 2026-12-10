#!/usr/bin/env bash
# Create a rocklog-vlic instance (docker compose project) on a Proxmox app VM.
#
# Usage: ./create_instance.sh <vm_ip> <instance> <vlic_port> <xmx> [cores] [image]
#   e.g. ./create_instance.sh 10.0.0.21 hartrodt 8085 22g 12 gixxi/vlic:24.01-SNAPSHOT-20261208-1530-1a2b3c4
#   test system from a production dump: VLIC_CUT_OFF=true VLIC_URL_PREFIX=https://test-x.planet-rocklog.com ./create_instance.sh …
#
# Renders compose.yml, .env, deploy.sh, backup.sh and import-legacy.sh (../lib/vlic_instance.sh) locally and copies them to
# root@<vm_ip>:/var/vlic/instances/<instance>. The app port is published on <vm_ip> (the bastion's nginx proxies to
# <vm_ip>:<port>); nREPL on 127.0.0.1:1<port> only. Refuses an instance that exists already.
# The VM needs read access to the private Docker Hub repo once: docker login -u <user> (an access token, read-only).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/vlic_instance.sh
. "$SCRIPT_DIR/../lib/vlic_instance.sh"

if [ $# -lt 4 ] || [ $# -gt 6 ]; then
    sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'
    exit 1
fi
IP=$1 INSTANCE=$2 PORT=$3 XMX=$4 CORES=${5:-4} IMAGE=${6:-gixxi/vlic:CHANGEME}
DIR=/var/vlic/instances/$INSTANCE

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
create_vlic_instance "$work/$INSTANCE" INSTANCE="$INSTANCE" VLIC_PORT="$PORT" XMX="$XMX" CORES="$CORES" \
    APP_BIND="$IP" IMAGE="$IMAGE" SWAP_HEADROOM_GB=8 \
    VLIC_URL_PREFIX="${VLIC_URL_PREFIX:-}" VLIC_CUT_OFF="${VLIC_CUT_OFF:-}"

if ssh "root@$IP" "test -e $DIR/.env"; then
    echo "$DIR exists on $IP - edit its .env instead" >&2; exit 1
fi
ssh "root@$IP" "mkdir -p /var/vlic/instances"
scp -rpq "$work/$INSTANCE" "root@$IP:/var/vlic/instances/"
ssh "root@$IP" "chmod 600 $DIR/.env && chmod 700 $DIR/ssh"

echo "✓ instance $INSTANCE created on $IP:$DIR"
echo "  app $IP:$PORT (bastion target), nREPL 127.0.0.1:1$PORT"
echo ""
echo "  ssh root@$IP 'cd $DIR && docker compose up -d && docker compose logs -f'"
echo "  later releases: ssh root@$IP '$DIR/deploy.sh <tag> -m why --now'   backup: '$DIR/backup.sh'"
[ "$IMAGE" = gixxi/vlic:CHANGEME ] && echo "  set IMAGE in $DIR/.env first"
echo "  nREPL from your machine: ssh -L 1$PORT:127.0.0.1:1$PORT root@$IP, then connect to localhost:1$PORT"
