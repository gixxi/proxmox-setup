#!/usr/bin/env bash
# Create a rocklog-vlic instance (docker compose project) on this single public Docker host.
#
# Usage: ./2_create_instance.sh <instance> <vlic_port> <xmx> [cores] [image]
#        VLIC_INSTANCES_DIR=/path ./2_create_instance.sh …     (default: /var/vlic/instances)
#        test system from a production dump: VLIC_CUT_OFF=true VLIC_URL_PREFIX=https://test-x.planet-rocklog.com ./2_create_instance.sh …
#
# Writes compose.yml, .env, deploy.sh, backup.sh and import-legacy.sh (../lib/vlic_instance.sh) to $VLIC_INSTANCES_DIR/<instance>. nginx runs locally and
# proxies to 127.0.0.1:<port>, so every port is published on loopback only. Refuses an instance that exists already.
# The host needs read access to the private Docker Hub repo once: docker login -u <user> (an access token, read-only).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/vlic_instance.sh
. "$SCRIPT_DIR/../lib/vlic_instance.sh"

if [ $# -lt 3 ] || [ $# -gt 5 ]; then
    sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'
    exit 1
fi
INSTANCE=$1 PORT=$2 XMX=$3 CORES=${4:-8} IMAGE=${5:-gixxi/vlic:CHANGEME}
DIR="${VLIC_INSTANCES_DIR:-/var/vlic/instances}/$INSTANCE"

create_vlic_instance "$DIR" INSTANCE="$INSTANCE" VLIC_PORT="$PORT" XMX="$XMX" CORES="$CORES" \
    APP_BIND=127.0.0.1 IMAGE="$IMAGE" SWAP_HEADROOM_GB=4 \
    VLIC_URL_PREFIX="${VLIC_URL_PREFIX:-}" VLIC_CUT_OFF="${VLIC_CUT_OFF:-}"

echo "instance $INSTANCE created in $DIR (all ports on 127.0.0.1: app $PORT, nREPL 1$PORT)"
echo ""
[ "$IMAGE" = gixxi/vlic:CHANGEME ] && echo "  set IMAGE in $DIR/.env first"
echo "  cd $DIR && docker compose up -d && docker compose logs -f"
echo "  later releases: $DIR/deploy.sh <tag> -m why --now   backup: $DIR/backup.sh"
echo "  nREPL from your machine: ssh -L 1$PORT:127.0.0.1:1$PORT <host>, then connect to localhost:1$PORT"
