#!/usr/bin/env bash
# setup_firewall.sh — Rocklog host firewall (iptables + ip6tables), one script for every host type.
# Replaces ufw. Background: rocklog-vlic doc/security/host_firewall.md and
# doc/security/incident-2026-10-15-hub16.md (Docker-published ports bypass ufw).
#
# PROFILES
#   proxmox        Proxmox VE node. SSH/mosh and ADMIN_TCP (8006) from ADMIN_SOURCES, everything from
#                  CLUSTER_SOURCES, OPEN_TCP (80 443) public. FORWARD policy DROP (as before).
#   bastion        nginx gateway VM. OPEN_TCP (80 443 8080 8443) public, SSH from ADMIN_SOURCES.
#   app-vm         Docker app VM behind the bastion. SSH from ADMIN_SOURCES; containers reachable only
#                  from BASTION_SOURCES on APP_CONTAINER_PORTS (8080).
#   docker-public  Single public Docker host (nginx + containers on loopback, e.g. hub16).
#                  OPEN_TCP (80 443) public; no container port reachable from the internet.
#
# USAGE (as root)
#   setup_firewall.sh <profile> [options]   generate, apply, ask for confirmation, roll back after
#                                           CONFIRM_SECS (60) or when the SSH session drops
#   setup_firewall.sh apply                 re-apply the installed config (used by the systemd unit)
#   setup_firewall.sh status                show the active rules and counters
#
# OPTIONS
#   --dry-run        print the generated rulesets, change nothing (no root needed)
#   --yes            no confirmation/rollback (fresh VM with console access, automation)
#   --install        persist: /usr/local/sbin/rocklog-firewall, /etc/rocklog-firewall.conf,
#                    rocklog-firewall.service; disables netfilter-persistent and the legacy
#                    /etc/network/if-pre-up.d/iptables hook (they restore stale Docker rules at boot)
#   --disable-ufw    "ufw disable" before applying (re-enabled on rollback). Purge later: apt purge ufw
#   --config FILE    settings file (default /etc/rocklog-firewall.conf); environment overrides it
#
# SETTINGS (environment or config file; lists are space separated)
#   ADMIN_SOURCES           SSH (22) sources, IPv4/IPv6/CIDR. REQUIRED. "any" = everywhere (explicit)
#   MOSH_SOURCES            mosh 60000-61000/udp; default: proxmox = ADMIN_SOURCES, others = any
#   OPEN_TCP                public TCP ports (ranges as 8080:8090); default per profile
#   ADMIN_TCP               TCP ports for ADMIN_SOURCES only; default proxmox 8006
#   CLUSTER_SOURCES         proxmox: cluster peers, all traffic accepted (corosync, migration, ...)
#   BASTION_SOURCES         app-vm: hosts that may reach APP_CONTAINER_PORTS. REQUIRED for app-vm
#   APP_CONTAINER_PORTS     container ports (after DNAT) for BASTION_SOURCES; default 8080
#   PUBLIC_CONTAINER_PORTS  container ports reachable from anywhere; default none
#   PUBLIC_IF               uplink interface; default: interface of the default route
#   SCAN_PORTS              egress guard: outbound TCP ports logged + blocked; default 23,2323,5555
#   FORWARD_POLICY          DROP|ACCEPT|"" (unchanged); default proxmox DROP, others unchanged
#   TCP_IPOPT_GUARD         yes|no; default yes. Drop IPv4 TCP packets carrying IP options in
#                           raw/PREROUTING, before conntrack, routing and the TCP stack (trigger of
#                           CVE-2026-98432; legitimate TCP never carries IPv4 options). All profiles,
#                           also covers forwarded traffic to containers/VMs that passes iptables.
#   IPV6_FRAG_GUARD         yes|no; default yes. Drop every IPv6 packet carrying a Fragment header
#                           (trigger of CVE-2026-139281, conntrack IPv6 reassembly lets fragments
#                           bypass stateful rules). Needs nft: IPv6 defrag runs at netfilter priority
#                           -400, before the raw table (-300), so ip6tables never sees the fragments.
#                           The nft table "ip6 rocklog_frag" hooks prerouting at -450. Side effect:
#                           fragmented IPv6 UDP (rare; large DNSSEC answers) is lost — resolvers fall
#                           back to TCP/IPv4. Switch off once a fixed kernel runs.
#
# DESIGN
#   Only our own chains are (re)written: ROCKLOG-RAW (raw table, IPv4), the nft table
#   ip6 rocklog_frag (IPV6_FRAG_GUARD), ROCKLOG-INPUT,
#   ROCKLOG-OUTPUT and DOCKER-USER, via iptables-restore --noflush. Docker's chains, the nat table
#   and VM NAT are never touched. PREROUTING/INPUT/OUTPUT jump to our chains first; ROCKLOG-INPUT
#   ends with DROP. Persistence is our own systemd unit (before docker.service), not
#   netfilter-persistent, which would also save and restore Docker's dynamic rules. Rules added by
#   hand with iptables are therefore NOT persistent — put them in here.

set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

CONF=/etc/rocklog-firewall.conf
SELF_INSTALL=/usr/local/sbin/rocklog-firewall
UNIT=/etc/systemd/system/rocklog-firewall.service
BACKUP_DIR=${BACKUP_DIR:-/var/backups/rocklog-firewall}
LEGACY_HOOK=/etc/network/if-pre-up.d/iptables
CONFIRM_SECS=${CONFIRM_SECS:-60}
SETTINGS=(PROFILE ADMIN_SOURCES MOSH_SOURCES OPEN_TCP ADMIN_TCP CLUSTER_SOURCES BASTION_SOURCES
          APP_CONTAINER_PORTS PUBLIC_CONTAINER_PORTS PUBLIC_IF SCAN_PORTS FORWARD_POLICY
          TCP_IPOPT_GUARD IPV6_FRAG_GUARD)

info() { echo "[firewall] $*"; }
warn() { echo "[firewall] WARNING: $*" >&2; }
die()  { echo "[firewall] ERROR: $*" >&2; exit 1; }

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

# ---------------------------------------------------------------- arguments
CMD=${1:-}; [ -n "$CMD" ] || usage 1; shift
DRY_RUN=no YES=no INSTALL=no DISABLE_UFW=no
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run)     DRY_RUN=yes ;;
        --yes)         YES=yes ;;
        --install)     INSTALL=yes ;;
        --disable-ufw) DISABLE_UFW=yes ;;
        --config)      CONF=${2:?--config needs a file}; shift ;;
        -h|--help)     usage 0 ;;
        *) die "unknown option $1" ;;
    esac
    shift
done

# ---------------------------------------------------------------- settings
# Environment wins over the config file.
load_settings() {
    local v; declare -gA ENV_SET=()
    for v in "${SETTINGS[@]}"; do [ -n "${!v+x}" ] && ENV_SET[$v]=${!v}; done
    if [ -f "$CONF" ]; then
        # shellcheck disable=SC1090
        . "$CONF"
    fi
    for v in "${!ENV_SET[@]}"; do printf -v "$v" '%s' "${ENV_SET[$v]}"; done
}

resolve_profile() {
    : "${ADMIN_SOURCES:?ADMIN_SOURCES must be set (use \"any\" to allow SSH from everywhere)}"
    case "$PROFILE" in
        proxmox)
            : "${OPEN_TCP=80 443}"; : "${ADMIN_TCP=8006}"; : "${MOSH_SOURCES=$ADMIN_SOURCES}"
            : "${FORWARD_POLICY=DROP}"; DOCKER=no ;;
        bastion)
            : "${OPEN_TCP=80 443 8080 8443}"; : "${ADMIN_TCP=}"; : "${MOSH_SOURCES=any}"; DOCKER=no ;;
        app-vm)
            : "${OPEN_TCP=}"; : "${ADMIN_TCP=}"; : "${MOSH_SOURCES=any}"; DOCKER=yes
            : "${BASTION_SOURCES:?BASTION_SOURCES must be set for app-vm (the bastion IP)}" ;;
        docker-public)
            : "${OPEN_TCP=80 443}"; : "${ADMIN_TCP=}"; : "${MOSH_SOURCES=any}"; DOCKER=yes ;;
        *) die "unknown profile '$PROFILE' (proxmox | bastion | app-vm | docker-public)" ;;
    esac
    : "${CLUSTER_SOURCES=}" "${BASTION_SOURCES=}" "${APP_CONTAINER_PORTS=8080}"
    : "${PUBLIC_CONTAINER_PORTS=}" "${SCAN_PORTS=23,2323,5555}" "${FORWARD_POLICY=}" "${TCP_IPOPT_GUARD=yes}"
    : "${IPV6_FRAG_GUARD=yes}"
    if [ -z "${PUBLIC_IF:-}" ]; then
        PUBLIC_IF=$(ip -o route show default 2>/dev/null | awk '{print $5; exit}')
    fi
    [ "$DOCKER" = no ] || [ -n "$PUBLIC_IF" ] || die "PUBLIC_IF not detectable (no default route); set it explicitly"

    local s p
    for s in $ADMIN_SOURCES $MOSH_SOURCES $CLUSTER_SOURCES $BASTION_SOURCES; do
        [[ $s == any || $s =~ ^[0-9a-fA-F:.]+(/[0-9]{1,3})?$ ]] || die "invalid source '$s'"
    done
    for s in $CLUSTER_SOURCES $BASTION_SOURCES; do [ "$s" != any ] || die "'any' not allowed in CLUSTER_SOURCES/BASTION_SOURCES"; done
    for p in $OPEN_TCP $ADMIN_TCP $APP_CONTAINER_PORTS $PUBLIC_CONTAINER_PORTS ${SCAN_PORTS//,/ }; do
        [[ $p =~ ^[0-9]{1,5}(:[0-9]{1,5})?$ ]] || die "invalid port '$p'"
    done
    [[ ${FORWARD_POLICY} =~ ^(|DROP|ACCEPT)$ ]] || die "FORWARD_POLICY must be DROP, ACCEPT or empty"
    [[ ${TCP_IPOPT_GUARD} =~ ^(yes|no)$ ]] || die "TCP_IPOPT_GUARD must be yes or no"
    [[ ${IPV6_FRAG_GUARD} =~ ^(yes|no)$ ]] || die "IPV6_FRAG_GUARD must be yes or no"
    [[ ${PUBLIC_IF} =~ ^[A-Za-z0-9._@-]*$ ]] || die "invalid PUBLIC_IF '$PUBLIC_IF'"
    if [ "$ADMIN_SOURCES" = any ]; then warn "SSH open to the whole internet (ADMIN_SOURCES=any)"; fi
}

# ---------------------------------------------------------------- rule generation
csv() { echo "$*" | tr -s ' ' ','; }

# sources_for <4|6> <list> — the entries of <list> that belong to the address family
sources_for() {
    local s
    for s in $2; do
        if [ "$s" = any ]; then echo any
        elif [[ $s == *:* ]]; then [ "$1" = 6 ] && echo "$s"
        else [ "$1" = 4 ] && echo "$s"
        fi
    done
    return 0
}
src() { [ "$1" = any ] || echo "-s $1 "; }

# gen_rules <4|6> — iptables-restore input for one address family
gen_rules() {
    local f=$1 s I=-A\ ROCKLOG-INPUT O=-A\ ROCKLOG-OUTPUT D=-A\ DOCKER-USER
    if [ "$f" = 4 ] && [ "$TCP_IPOPT_GUARD" = yes ]; then
        # IHL (low nibble of byte 0) > 5 = IP options present. TCP only: IGMP needs Router Alert.
        local R="-A ROCKLOG-RAW -p tcp -m u32 --u32 \"0>>24&0xF=6:15\""
        echo "*raw"
        echo ":ROCKLOG-RAW - [0:0]"
        echo "$R -m limit --limit 6/minute -j LOG --log-prefix \"FW-IPOPT-DROP \""
        echo "$R -j DROP"
        echo "COMMIT"
    fi
    echo "*filter"
    echo ":ROCKLOG-INPUT - [0:0]"
    echo ":ROCKLOG-OUTPUT - [0:0]"
    [ "$DOCKER" = yes ] && echo ":DOCKER-USER - [0:0]"

    echo "$I -i lo -j ACCEPT"
    echo "$I -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT"
    echo "$I -m conntrack --ctstate INVALID -j DROP"
    if [ "$f" = 4 ]; then
        echo "$I -p icmp --icmp-type echo-request -m limit --limit 20/second -j ACCEPT"
        echo "$I -p udp --sport 67 --dport 68 -j ACCEPT"
    else
        echo "$I -p ipv6-icmp -j ACCEPT"
        echo "$I -s fe80::/10 -p udp --dport 546 -j ACCEPT"
    fi
    for s in $(sources_for "$f" "$ADMIN_SOURCES"); do
        echo "$I $(src "$s")-p tcp --dport 22 -j ACCEPT"
        [ -z "$ADMIN_TCP" ] || echo "$I $(src "$s")-p tcp -m multiport --dports $(csv "$ADMIN_TCP") -j ACCEPT"
    done
    for s in $(sources_for "$f" "$MOSH_SOURCES"); do
        echo "$I $(src "$s")-p udp --dport 60000:61000 -j ACCEPT"
    done
    [ -z "$OPEN_TCP" ] || echo "$I -p tcp -m multiport --dports $(csv "$OPEN_TCP") -j ACCEPT"
    for s in $(sources_for "$f" "$CLUSTER_SOURCES"); do
        echo "$I -s $s -j ACCEPT"
    done
    echo "$I -m limit --limit 6/minute -j LOG --log-prefix \"FW-IN-DROP \""
    echo "$I -j DROP"

    # Egress guard for host processes (botnet scan targets). Replies first: a client whose *source*
    # port happens to be 23/2323/5555 must still get its SYN-ACK from nginx.
    echo "$O -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN"
    echo "$O -p tcp -m multiport --dports $SCAN_PORTS -m conntrack --ctstate NEW -j LOG --log-prefix \"EGRESS-SCAN \" --log-uid"
    echo "$O -p tcp -m multiport --dports $SCAN_PORTS -j REJECT"

    if [ "$DOCKER" = yes ]; then
        # FORWARD path of containers. Ports here are container ports (after DNAT).
        echo "$D -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN"
        echo "$D -p tcp -m multiport --dports $SCAN_PORTS -m conntrack --ctstate NEW -j LOG --log-prefix \"EGRESS-SCAN-CT \""
        echo "$D -p tcp -m multiport --dports $SCAN_PORTS -j DROP"
        for s in $(sources_for "$f" "$BASTION_SOURCES"); do
            echo "$D -i $PUBLIC_IF -s $s -p tcp -m multiport --dports $(csv "$APP_CONTAINER_PORTS") -j RETURN"
        done
        [ -z "$PUBLIC_CONTAINER_PORTS" ] || echo "$D -i $PUBLIC_IF -p tcp -m multiport --dports $(csv "$PUBLIC_CONTAINER_PORTS") -j RETURN"
        echo "$D -i $PUBLIC_IF -m conntrack --ctstate NEW -m limit --limit 6/minute -j LOG --log-prefix \"FW-CT-DROP \""
        echo "$D -i $PUBLIC_IF -m conntrack --ctstate NEW -j DROP"
        echo "$D -j RETURN"
    fi
    echo "COMMIT"
}

# gen_frag_guard — nft input for IPV6_FRAG_GUARD (CVE-2026-139281). Priority -450 runs before
# nf_defrag_ipv6 (-400); the leading "table"/"delete table" make the load idempotent and atomic.
FRAG_TABLE="ip6 rocklog_frag"
gen_frag_guard() {
    echo "table $FRAG_TABLE"
    echo "delete table $FRAG_TABLE"
    echo "table $FRAG_TABLE {"
    echo "    chain prerouting {"
    echo "        type filter hook prerouting priority -450; policy accept;"
    echo "        exthdr frag exists limit rate 6/minute log prefix \"FW-FRAG6-DROP \""
    echo "        exthdr frag exists counter drop"
    echo "    }"
    echo "}"
}

# ---------------------------------------------------------------- apply
have_v6() { [ -f /proc/net/if_inet6 ] && command -v ip6tables-restore >/dev/null; }
families() { echo 4; if have_v6; then echo 6; fi; }
ipt() { if [ "$1" = 4 ]; then echo iptables; else echo ip6tables; fi; }

# ensure_first <cmd> <table> <builtin-chain> <target> — exactly one jump, at position 1
ensure_first() {
    if [ "$("$1" -t "$2" -S "$3" | sed -n 2p)" != "-A $3 -j $4" ]; then
        remove_jumps "$@"
        "$1" -t "$2" -I "$3" 1 -j "$4"
    fi
}
# remove_jumps <cmd> <table> <builtin-chain> <target>
remove_jumps() { while "$1" -t "$2" -D "$3" -j "$4" 2>/dev/null; do :; done; }

# drop_raw_guard — remove ROCKLOG-RAW (TCP_IPOPT_GUARD=no, or rollback to a ruleset without it)
drop_raw_guard() {
    remove_jumps iptables raw PREROUTING ROCKLOG-RAW
    if iptables -t raw -F ROCKLOG-RAW 2>/dev/null; then iptables -t raw -X ROCKLOG-RAW; fi
}

drop_frag_guard() { if command -v nft >/dev/null; then nft delete table $FRAG_TABLE 2>/dev/null || true; fi; }

apply_frag_guard() {
    if [ "$IPV6_FRAG_GUARD" = no ] || ! have_v6; then drop_frag_guard; return 0; fi
    if ! command -v nft >/dev/null; then
        warn "IPV6_FRAG_GUARD=yes but nft is missing — CVE-2026-139281 NOT mitigated (apt install nftables)"
        return 0
    fi
    gen_frag_guard | nft -f -
}

apply_rules() {
    local f t
    apply_frag_guard
    for f in $(families); do
        t=$(ipt "$f")
        gen_rules "$f" | "$t-restore" --noflush
        if [ "$f" = 4 ]; then
            if [ "$TCP_IPOPT_GUARD" = yes ]; then ensure_first "$t" raw PREROUTING ROCKLOG-RAW
            else drop_raw_guard; fi
        fi
        ensure_first "$t" filter INPUT ROCKLOG-INPUT
        ensure_first "$t" filter OUTPUT ROCKLOG-OUTPUT
        "$t" -P INPUT DROP
        [ -z "$FORWARD_POLICY" ] || "$t" -P FORWARD "$FORWARD_POLICY"
    done
}

ROLLBACK_FILES=() FRAG_ROLLBACK="" UFW_WAS_ACTIVE=no
rollback() {
    trap - HUP INT TERM
    warn "rolling back to the previous ruleset"
    local f i=0
    for f in $(families); do "$(ipt "$f")-restore" < "${ROLLBACK_FILES[$i]}"; i=$((i + 1)); done
    # iptables-restore only replaces the tables in the backup; raw is absent if it wasn't loaded
    grep -q '^\*raw' "${ROLLBACK_FILES[0]}" || drop_raw_guard
    drop_frag_guard
    if [ -s "${FRAG_ROLLBACK:-}" ]; then nft -f "$FRAG_ROLLBACK"; fi
    if [ "$UFW_WAS_ACTIVE" = yes ]; then ufw --force enable >/dev/null && info "ufw re-enabled"; fi
    die "not confirmed — previous ruleset restored"
}

confirm_or_rollback() {
    trap rollback HUP INT TERM
    [ -t 0 ] || { rollback; }
    echo
    info "Rules are active. Open a NEW SSH session now and check that it works."
    printf '[firewall] Type "yes" within %ss to keep them (anything else / timeout / lost session = rollback): ' "$CONFIRM_SECS"
    local answer=""
    read -r -t "$CONFIRM_SECS" answer || true
    [ "$answer" = yes ] || rollback
    trap - HUP INT TERM
    info "confirmed"
}

install_persistent() {
    local v
    [ "$(readlink -f "$0")" = "$SELF_INSTALL" ] || install -m 700 "$0" "$SELF_INSTALL"
    ( umask 077
      { echo "# rocklog-firewall settings — written by setup_firewall.sh --install on $(date -Is)"
        for v in "${SETTINGS[@]}"; do printf '%s=%q\n' "$v" "${!v}"; done
      } > "$CONF" )
    cat > "$UNIT" <<EOF
[Unit]
Description=Rocklog host firewall (iptables/ip6tables)
Documentation=man:iptables(8)
DefaultDependencies=no
Wants=network-pre.target
After=local-fs.target systemd-modules-load.service
Before=network-pre.target docker.service shutdown.target
Conflicts=shutdown.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$SELF_INSTALL apply --yes --config $CONF

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable rocklog-firewall.service >/dev/null
    info "installed: $SELF_INSTALL, $CONF, $UNIT (enabled)"

    if systemctl is-enabled netfilter-persistent >/dev/null 2>&1; then
        systemctl disable netfilter-persistent >/dev/null
        info "disabled netfilter-persistent (would restore stale Docker rules at boot)"
    fi
    if [ -f "$LEGACY_HOOK" ]; then
        mv "$LEGACY_HOOK" "$LEGACY_HOOK.disabled-by-rocklog-firewall"   # run-parts skips names with dots
        info "disabled legacy hook $LEGACY_HOOK"
    fi
    if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q 'Status: active'; then
        warn "ufw is still active and will reload its rules at boot — rerun with --disable-ufw"
    fi
}

# ---------------------------------------------------------------- commands
need_root() { [ "$(id -u)" -eq 0 ] || die "must run as root"; }

cmd_status() {
    local f t
    for f in $(families); do
        t=$(ipt "$f")
        echo "===== $t"
        if [ "$f" = 4 ]; then
            "$t" -t raw -S PREROUTING | head -2
            "$t" -t raw -L ROCKLOG-RAW -nv --line-numbers 2>/dev/null || echo "(ROCKLOG-RAW missing — TCP_IPOPT_GUARD off or not applied)"
        else
            nft list table $FRAG_TABLE 2>/dev/null || echo "(nft table $FRAG_TABLE missing — IPV6_FRAG_GUARD off, not applied or nft missing)"
        fi
        "$t" -S INPUT | head -3; "$t" -S OUTPUT | head -2
        "$t" -L ROCKLOG-INPUT -nv --line-numbers 2>/dev/null || echo "(ROCKLOG-INPUT missing)"
        "$t" -L ROCKLOG-OUTPUT -nv --line-numbers 2>/dev/null || true
        "$t" -L DOCKER-USER -nv --line-numbers 2>/dev/null || true
    done
    unit_state() { local s; s=$(systemctl is-enabled "$1" 2>/dev/null) || true; echo "${s:-not-installed}"; }
    echo "===== persistence"
    echo "rocklog-firewall.service: $(unit_state rocklog-firewall)"
    echo "netfilter-persistent:     $(unit_state netfilter-persistent)"
    if command -v ufw >/dev/null; then echo "ufw:                      $(ufw status 2>/dev/null | head -1)"
    else echo "ufw:                      not installed"; fi
    if "$(ipt 4)" -S INPUT | grep -q -- '-j ufw'; then
        echo "note: leftover ufw jumps in INPUT (unreachable behind ROCKLOG-INPUT; gone after reboot)"
    fi
}

cmd_apply() {   # boot / re-apply: settings from config, no confirmation
    need_root
    [ -n "${PROFILE:-}" ] || die "no PROFILE in $CONF — run setup_firewall.sh <profile> --install first"
    resolve_profile
    apply_rules
    info "applied profile $PROFILE"
}

cmd_profile() {
    PROFILE=$CMD
    resolve_profile
    if [ "$DRY_RUN" = yes ]; then
        local f
        for f in 4 6; do
            echo "### $(ipt "$f")-restore --noflush"; gen_rules "$f"
            if [ "$f" = 6 ] && [ "$IPV6_FRAG_GUARD" = yes ]; then
                echo "### nft -f - (IPV6_FRAG_GUARD, only on hosts with IPv6)"; gen_frag_guard
            fi
            echo "### then: $([ "$f" = 4 ] && [ "$TCP_IPOPT_GUARD" = yes ] && echo "raw PREROUTING -> ROCKLOG-RAW, ")INPUT/OUTPUT jump to ROCKLOG-INPUT/ROCKLOG-OUTPUT at position 1, INPUT policy DROP${FORWARD_POLICY:+, FORWARD policy $FORWARD_POLICY}"
        done
        return
    fi
    need_root
    if [ "$PROFILE" = proxmox ] && command -v pve-firewall >/dev/null \
       && pve-firewall status 2>/dev/null | grep -q 'enabled'; then
        die "pve-firewall is enabled — it manages INPUT itself. Use the Proxmox firewall (Datacenter > Firewall) or disable it first."
    fi
    if [ "$YES" = no ] && [ ! -t 0 ]; then die "no terminal for the confirmation — run interactively or pass --yes"; fi

    local ts f
    ts=$(date +%Y%m%dT%H%M%S)
    mkdir -p -m 700 "$BACKUP_DIR"
    for f in $(families); do
        "$(ipt "$f")-save" > "$BACKUP_DIR/$ts.v$f"
        ROLLBACK_FILES+=("$BACKUP_DIR/$ts.v$f")
    done
    if command -v nft >/dev/null; then
        FRAG_ROLLBACK=$BACKUP_DIR/$ts.nft6
        nft list table $FRAG_TABLE > "$FRAG_ROLLBACK" 2>/dev/null || : > "$FRAG_ROLLBACK"
    fi
    info "previous ruleset saved to $BACKUP_DIR/$ts.v*"

    if [ "$DISABLE_UFW" = yes ] && command -v ufw >/dev/null && ufw status | grep -q 'Status: active'; then
        UFW_WAS_ACTIVE=yes
        ufw disable >/dev/null
        info "ufw disabled"
    fi

    apply_rules
    info "applied profile $PROFILE (public interface: ${PUBLIC_IF:-n/a})"
    [ "$YES" = yes ] || confirm_or_rollback
    [ "$INSTALL" = no ] || install_persistent
    if [ "$UFW_WAS_ACTIVE" = yes ]; then info "ufw is disabled; remove it with: apt purge ufw"; fi
    [ "$INSTALL" = yes ] || warn "not persistent — rerun with --install to survive a reboot"
}

case "$CMD" in
    status) need_root; load_settings; DOCKER=no; cmd_status ;;
    apply)  load_settings; cmd_apply ;;
    proxmox|bastion|app-vm|docker-public) load_settings; cmd_profile ;;
    -h|--help|help) usage 0 ;;
    *) die "unknown command '$CMD'" ;;
esac
