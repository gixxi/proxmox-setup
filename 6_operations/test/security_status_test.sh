#!/usr/bin/env bash
# security_status_test.sh — runs ../security_status.sh against stubbed host state (uname, dpkg-query,
# pveversion, systemctl, iptables, …) and checks the kernel / pve-manager verdicts. Needs bash and
# dpkg (for dpkg --compare-versions), no root, changes nothing on the machine.
#
#   6_operations/test/security_status_test.sh
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../security_status.sh"
command -v dpkg >/dev/null || { echo "dpkg required" >&2; exit 64; }

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
PASS=0 FAILED=0

stub() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$WORK/bin/$1"; chmod +x "$WORK/bin/$1"; }

# scenario <name> <debian major> <uname -r> <uname -v> <pve-manager or ""> [expect-regex ...]
scenario() {
    local name=$1 deb=$2 rel=$3 ver=$4 pm=$5; shift 5
    rm -rf "${WORK:?}/bin" "${WORK:?}/boot"; mkdir -p "$WORK/bin" "$WORK/boot"
    printf 'NAME="Debian GNU/Linux"\nVERSION_ID="%s"\nPRETTY_NAME="Debian %s (test)"\n' "$deb" "$deb" > "$WORK/os-release"
    touch "$WORK/boot/vmlinuz-$rel"
    stub uname "case \$1 in -r) echo '$rel' ;; -v) echo '$ver' ;; *) /usr/bin/uname \"\$@\" ;; esac"
    stub dpkg-query "case \${@: -1} in apt) [ $deb = 13 ] && echo 3.0.4 || echo 2.6.2 ;; pve-manager) echo '$pm' ;;
        libpve-access-control) echo '${ACCESS_CONTROL:-9.2.6}' ;; spiceterm) echo '${SPICETERM:-3.4.3}' ;;
        vncterm) echo 1.9.3 ;; qemu-server) echo '${QEMU_SERVER:-9.2.26}' ;; *) exit 1 ;; esac"
    [ -z "$pm" ] || stub pveversion "echo 'pve-manager/$pm/test (running kernel: $rel)'"
    stub apt "echo 'Listing... Done'"
    stub systemctl 'case $3 in rocklog-firewall.service) exit 0 ;; *) exit 3 ;; esac'
    stub iptables "echo '-A PREROUTING -j ROCKLOG-RAW'"
    stub ip 'exit 0'
    stub ss "${SS_OUT:+echo '$SS_OUT'}"
    stub hostname "echo $name"
    out=$(PATH="$WORK/bin:$PATH" SECURITY_STATUS_OS_RELEASE="$WORK/os-release" \
          SECURITY_STATUS_BOOT_DIR="$WORK/boot" bash "$SCRIPT" 2>&1)
    local ok=yes re
    for re in "$@"; do
        grep -Eq -- "$re" <<<"$out" || { ok=no; echo "  missing: $re"; }
    done
    if [ $ok = yes ]; then PASS=$((PASS + 1)); echo "PASS  $name"
    else FAILED=$((FAILED + 1)); echo "FAIL  $name"; sed 's/^/      | /' <<<"$out"; fi
}

D13_OLD='#1 SMP PREEMPT_DYNAMIC Debian 6.12.118-1 (2026-11-22) x86_64 GNU/Linux'
D13_NEW='#1 SMP PREEMPT_DYNAMIC Debian 6.12.122-1 (2026-12-15) x86_64 GNU/Linux'
D12_OLD='#1 SMP PREEMPT_DYNAMIC Debian 6.1.192-3 (2026-11-20) x86_64 GNU/Linux'
D12_NEW='#1 SMP PREEMPT_DYNAMIC Debian 6.1.195-1 (2026-12-15) x86_64 GNU/Linux'
D12_BPO='#1 SMP PREEMPT_DYNAMIC Debian 6.12.122-1~deb12u1 (2026-12-15) x86_64 GNU/Linux'
PVE_V='#1 SMP PREEMPT_DYNAMIC PMX 7.0.14-35 (2026-12-14T19:49Z) x86_64 GNU/Linux'

scenario debian13-unpatched 13 6.12.118-1-amd64 "$D13_OLD" "" \
    'FAIL  running Debian kernel 6\.12\.118-1 < 6\.12\.122-1 \(CVE-2026-139281'
scenario debian13-patched   13 6.12.122-1-amd64 "$D13_NEW" "" \
    'OK    running Debian kernel 6\.12\.122-1 '
scenario debian12-unpatched 12 6.1.0-41-amd64   "$D12_OLD" "" \
    'FAIL  running Debian kernel 6\.1\.192-3 < 6\.1\.195-1 '
scenario debian12-patched   12 6.1.0-42-amd64   "$D12_NEW" "" \
    'OK    running Debian kernel 6\.1\.195-1 '
scenario debian12-backport  12 6.12.122-amd64   "$D12_BPO" "" \
    'OK    running Debian kernel 6\.12\.122-1~deb12u1 '
scenario non-debian-kernel  13 6.18.0-custom    '#1 SMP custom' "" \
    'WARN  running kernel is not a Debian build'
# hub22 as of 2026-12-28: pve-manager 9.3.1, kernel 7.0.14-35-pve, PSA 130/140/141/144 packages
scenario pve-hub22          13 7.0.14-35-pve    "$PVE_V" 9.3.1 \
    'OK    pve-manager 9\.3\.1' 'OK    running Proxmox kernel 7\.0\.14-35-pve' \
    'OK    IPv4 TCP IP-options guard' 'OK    libpve-access-control 9\.2\.6' \
    'OK    spiceterm 3\.4\.3' 'OK    vncterm 1\.9\.3' 'OK    qemu-server 9\.2\.26'
SPICETERM=3.4.2 ACCESS_CONTROL=9.2.5 QEMU_SERVER=9.2.24 \
scenario pve-old-packages   13 7.0.14-35-pve    "$PVE_V" 9.3.1 \
    'FAIL  spiceterm 3\.4\.2 < 3\.4\.3 \(PSA-2026-00144-1/CVE-2026-157312, console escape\)' \
    'FAIL  libpve-access-control 9\.2\.5 < 9\.2\.6 \(PSA-2026-00140-1' \
    'FAIL  qemu-server 9\.2\.24 < 9\.2\.26'
SS_OUT='LISTEN 0 4096 0.0.0.0:5432 0.0.0.0:*' \
scenario postgres-exposed   13 6.12.122-1-amd64 "$D13_NEW" "" \
    'FAIL  database/admin port'
scenario pve-kernel-7.3     13 7.3.6-1-pve      "$PVE_V" 9.3.1 \
    'OK    running Proxmox kernel 7\.3\.6-1-pve'
scenario pve-old-kernel     13 7.0.14-30-pve    "$PVE_V" 9.3.1 \
    'FAIL  running Proxmox kernel 7\.0\.14-30-pve < 7\.0\.14-31-pve'
scenario pve-old-manager    13 7.0.14-35-pve    "$PVE_V" 9.2.28 \
    'FAIL  pve-manager 9\.2\.28 < 9\.2\.29'

echo "== $PASS passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
