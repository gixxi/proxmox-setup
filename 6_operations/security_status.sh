#!/usr/bin/env bash
# security_status.sh — read-only patch and hardening status of one host (Proxmox node, Debian VM,
# bastion, public Docker host). Changes nothing; run it before and after a maintenance window and
# paste the output into the ticket.
#
# USAGE (as root, so firewall and package state are visible)
#   6_operations/security_status.sh            check against the local apt cache
#   6_operations/security_status.sh --refresh  run "apt-get update" first (only change it makes)
#
# Exit code: 0 all OK, 1 at least one FAIL, 2 only WARN.
#
# What it checks, and why (rows in SECURITY.md):
#   - pending upgrades, security pocket first                    #16 #17 #19 #24
#   - running kernel = newest installed, reboot-required          #16 #19 #22 #24
#   - running kernel >= fixed version: Proxmox kernel on nodes,
#     Debian kernel (DSA-6716-1, CVE-2026-139281) elsewhere       #16 #22 #24
#   - apt version (CVE-2026-109518)                               #17
#   - pve-manager >= 9.2.29 on Proxmox nodes (PSA-2026-00103-1)   #23
#   - Proxmox PAM, console and qemu-server fixes on nodes
#     (PSA-2026-00130-1, -00140-1, -00141-1, -00144-1)            #26
#   - Rocklog firewall active; IPv6 fragment guard on hosts with a
#     global IPv6 address (CVE-2026-139281); IPv4 IP-options guard #16 #22
#   - services still running old libraries (needrestart)          #24 (OpenSSL)
#   - TCP ports listening on a non-loopback address               principle 1
set -uo pipefail

REFRESH=no
case "${1:-}" in
    --refresh) REFRESH=yes ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    "") ;;
    *) echo "unknown option: $1 (see --help)" >&2; exit 64 ;;
esac

# Minimum versions. Raise them here when a new advisory lands, and note it in SECURITY.md.
MIN_APT_13=3.0.4          # DSA-6607-1
MIN_APT_12=2.6.2          # DLA-4880-1
MIN_PVE_MANAGER=9.2.29    # PSA-2026-00103-1
# Proxmox packages, checked on nodes only: "package minimum advisory" per line.
MIN_PVE_PKGS="
libpve-access-control 9.2.6 PSA-2026-00140-1/-00141-1,_PAM_authentication
spiceterm 3.4.3 PSA-2026-00144-1/CVE-2026-157312,_console_escape
vncterm 1.9.3 PSA-2026-00144-1/CVE-2026-157312,_console_escape
qemu-server 9.2.26 PSA-2026-00130-1,_snapshot_to_host_root
"   # qemu-server: sources name 9.2.25 and 9.2.26; the higher one is required
MIN_PVE_KERNEL=7.0.14-31  # CVE-2026-139281 (Proxmox staff, forum); 7.0.14-25 covered PSA-2026-00080-1
# Debian kernels, by upstream series of the running kernel (DSA-6716-1, CVE-2026-139281).
# The trailing "~" also accepts the bookworm backport build 6.12.122-1~deb12u1.
MIN_DEB_KERNEL_6_12=6.12.122-1~   # trixie, and bookworm's linux-6.12
MIN_DEB_KERNEL_6_1=6.1.195-1      # bookworm

# Overridable for tests only (6_operations/test/security_status_test.sh).
OS_RELEASE=${SECURITY_STATUS_OS_RELEASE:-/etc/os-release}
BOOT_DIR=${SECURITY_STATUS_BOOT_DIR:-/boot}

FAILS=0 WARNS=0
ok()   { printf '  OK    %s\n' "$*"; }
warn() { printf '  WARN  %s\n' "$*"; WARNS=$((WARNS + 1)); }
fail() { printf '  FAIL  %s\n' "$*"; FAILS=$((FAILS + 1)); }
info() { printf '  INFO  %s\n' "$*"; }
have() { command -v "$1" >/dev/null 2>&1; }
ver_ge() { dpkg --compare-versions "$1" ge "$2"; }
pkg_ver() { dpkg-query -W -f='${Version}' "$1" 2>/dev/null; }

[ "$(id -u)" -eq 0 ] || echo "note: not root — firewall and some package checks will be incomplete" >&2
have dpkg || { echo "dpkg not found: this script is for Debian/Proxmox hosts" >&2; exit 64; }

# shellcheck source=/dev/null
. "$OS_RELEASE"
DEB_MAJOR=${VERSION_ID%%.*}
IS_PVE=no; have pveversion && IS_PVE=yes

echo "== $(hostname -f 2>/dev/null || hostname)  $(date -u +%FT%TZ)"
echo "   ${PRETTY_NAME}$( [ $IS_PVE = yes ] && echo ", $(pveversion 2>/dev/null)")"
echo "   kernel $(uname -r)  $(uname -v)"

echo "-- packages"
if [ $REFRESH = yes ]; then
    apt-get update -qq >/dev/null 2>&1 && ok "apt-get update" || fail "apt-get update failed"
else
    stamp=/var/lib/apt/periodic/update-success-stamp
    [ -e "$stamp" ] || stamp=/var/cache/apt/pkgcache.bin
    if mtime=$(stat -c %Y "$stamp" 2>/dev/null); then
        age_h=$(( ( $(date +%s) - mtime ) / 3600 ))
        [ "$age_h" -le 24 ] && info "apt cache ${age_h}h old" \
            || warn "apt cache ${age_h}h old — results may be stale, re-run with --refresh"
    else
        warn "apt cache age unknown — re-run with --refresh"
    fi
fi
upg=$(apt list --upgradable 2>/dev/null | grep -v '^Listing' || true)
sec=$(grep -E -- '-security|pve-enterprise|pve-no-subscription' <<<"$upg" || true)
n_upg=$(grep -c . <<<"$upg" || true); n_sec=$(grep -c . <<<"$sec" || true)
if [ "$n_sec" -gt 0 ]; then
    fail "$n_sec security/Proxmox upgrade(s) pending (of $n_upg) — apt-get full-upgrade, then reboot"
    sed 's/^/          /' <<<"$sec" | head -15
elif [ "$n_upg" -gt 0 ]; then
    warn "$n_upg non-security upgrade(s) pending"
else
    ok "no pending upgrades"
fi

apt_v=$(pkg_ver apt)
case $DEB_MAJOR in
    13) ver_ge "$apt_v" "$MIN_APT_13" && ok "apt $apt_v" || fail "apt $apt_v < $MIN_APT_13 (CVE-2026-109518)" ;;
    12) ver_ge "$apt_v" "$MIN_APT_12" && ok "apt $apt_v" || fail "apt $apt_v < $MIN_APT_12 (CVE-2026-109518)" ;;
    *)  warn "$NAME $VERSION_ID: no apt minimum known — check the tracker" ;;
esac

if [ $IS_PVE = yes ]; then
    pm=$(pkg_ver pve-manager)
    ver_ge "$pm" "$MIN_PVE_MANAGER" && ok "pve-manager $pm" \
        || fail "pve-manager $pm < $MIN_PVE_MANAGER (PSA-2026-00103-1, nfsd pre-auth RCE)"
    while read -r pkg min why; do
        [ -n "$pkg" ] || continue
        why=${why//_/ }
        v=$(pkg_ver "$pkg")
        if [ -z "$v" ]; then
            warn "$pkg not installed — cannot check $why"
        elif ver_ge "$v" "$min"; then
            ok "$pkg $v"
        else
            fail "$pkg $v < $min ($why)"
        fi
    done <<<"$MIN_PVE_PKGS"
fi

echo "-- kernel"
run=$(uname -r)
if [ $IS_PVE = yes ]; then
    # 7.0.14-30-pve -> 7.0.14-30
    rv=${run%-pve}
    ver_ge "$rv" "$MIN_PVE_KERNEL" && ok "running Proxmox kernel $run" \
        || fail "running Proxmox kernel $run < $MIN_PVE_KERNEL-pve (CVE-2026-139281, PSA-2026-00080-1)"
fi
newest=$(ls "$BOOT_DIR"/vmlinuz-* 2>/dev/null | sed 's|.*/vmlinuz-||' | sort -V | tail -1)
if [ -n "$newest" ] && [ "$newest" != "$run" ]; then
    fail "running $run, newest installed $newest — reboot needed"
elif [ -e /var/run/reboot-required ]; then
    fail "reboot required ($(tr '\n' ' ' < /var/run/reboot-required.pkgs 2>/dev/null))"
else
    ok "running the newest installed kernel"
fi
if [ $IS_PVE = no ]; then
    # uname -v on Debian ends with "Debian 6.12.118-1 (2026-11-22)"
    dv=$(uname -v | sed -n 's/.*Debian \([^ ]*\).*/\1/p')
    case $dv in
        6.12.*) min_k=$MIN_DEB_KERNEL_6_12 ;;
        6.1.*)  min_k=$MIN_DEB_KERNEL_6_1 ;;
        *)      min_k= ;;
    esac
    if [ -z "$dv" ]; then
        warn "running kernel is not a Debian build (uname -v) — check CVE-2026-139281 by hand"
    elif [ -z "$min_k" ]; then
        warn "Debian kernel $dv: no minimum known for this series — check the tracker for CVE-2026-139281"
    elif ver_ge "$dv" "$min_k"; then
        ok "running Debian kernel $dv (CVE-2026-139281, DSA-6716-1)"
    else
        fail "running Debian kernel $dv < ${min_k%\~} (CVE-2026-139281, DSA-6716-1) — apt-get full-upgrade, reboot"
    fi
fi

echo "-- firewall"
if systemctl is-active --quiet rocklog-firewall.service 2>/dev/null; then
    ok "rocklog-firewall.service active"
else
    fail "rocklog-firewall.service not active — 2_infrastructure/setup_firewall.sh <profile> --install"
fi
if systemctl is-active --quiet ufw 2>/dev/null; then
    warn "ufw still active (does not see Docker ports) — apt purge ufw after the firewall rollout"
fi
# grep -q reads from a here-string, not a pipe: with pipefail, grep -q closing the pipe early could
# fail the writer with SIGPIPE and turn a match into a false FAIL.
if have iptables && grep -q ROCKLOG-RAW <<<"$(iptables -t raw -S PREROUTING 2>/dev/null)"; then
    ok "IPv4 TCP IP-options guard (ROCKLOG-RAW, CVE-2026-98432)"
else
    fail "ROCKLOG-RAW missing in raw/PREROUTING (CVE-2026-98432)"
fi
gv6=$(ip -6 -o addr show scope global 2>/dev/null | awk '{print $2" "$4}')
if [ -z "$gv6" ]; then
    ok "no global IPv6 address — CVE-2026-139281 not reachable from outside"
elif have nft && nft list table ip6 rocklog_frag >/dev/null 2>&1; then
    ok "IPv6 fragment guard (nft ip6 rocklog_frag) on $(tr '\n' ' ' <<<"$gv6")"
else
    fail "global IPv6 ($(tr '\n' ' ' <<<"$gv6")) without fragment guard — CVE-2026-139281 open; re-run setup_firewall.sh <profile> --install"
fi

echo "-- services"
if have needrestart; then
    nr=$(needrestart -b -r l 2>/dev/null)
    svc=$(grep -c '^NEEDRESTART-SVC' <<<"$nr" || true)
    ksta=$(sed -n 's/^NEEDRESTART-KSTA: //p' <<<"$nr")
    [ "$svc" -eq 0 ] && ok "no service runs outdated libraries" \
        || { warn "$svc service(s) still use replaced libraries (e.g. OpenSSL):"; grep '^NEEDRESTART-SVC' <<<"$nr" | sed 's/^NEEDRESTART-SVC: /          /' | head -10; }
    [ "${ksta:-1}" = 1 ] || warn "needrestart kernel status $ksta (2/3 = newer kernel pending)"
    nrv=$(pkg_ver needrestart)
    [ "$DEB_MAJOR" != 13 ] || ver_ge "$nrv" "3.11-1.1~deb13u1" || fail "needrestart $nrv < 3.11-1.1~deb13u1 (DSA-6637-1, local root)"
else
    info "needrestart not installed — restart OpenSSL users (nginx, sshd, …) or reboot after upgrades"
fi
info "OpenSSL $(pkg_ver libssl3t64 || true)$(pkg_ver libssl3 || true)"

echo "-- listening TCP on non-loopback addresses"
if have ss; then
    ss -Hltnp 2>/dev/null | awk '$4 !~ /^(127\.|\[::1\]|\[::ffff:127\.)/ {print $4, $6}' \
        | sed 's/users:((\("[^"]*"\).*/\1/' | sort -u | sed 's/^/          /'
    listen=$(ss -Hltn 2>/dev/null | awk '{print $4}')
    grep -Eq '^(0\.0\.0\.0|\*|\[::\]):(2049|111)$' <<<"$listen" \
        && info "NFS/rpcbind listening on all interfaces — the firewall must restrict them to CLUSTER_SOURCES"
    grep -Eq '^(0\.0\.0\.0|\*|\[::\]):(5432|543[0-9]|4050|5984)$' <<<"$listen" \
        && fail "database/admin port (Postgres, nREPL 4050, CouchDB 5984) bound to all interfaces"
fi

echo "== result: $FAILS FAIL, $WARNS WARN"
[ "$FAILS" -gt 0 ] && exit 1
[ "$WARNS" -gt 0 ] && exit 2
exit 0
