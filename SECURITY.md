# Security review — proxmox-setup

Review of 2026-10-15, triggered by the hub16 incident (rocklog-vlic
`doc/security/incident-2026-10-15-hub16.md`): CouchDB 1.6.1 without admin and an nREPL bound to
`0.0.0.0` were published on the internet by `docker run -p …`; ufw did not filter them, an attacker
executed code in a tenant container and used it for port scans.

## Principles

1. **Containers publish on loopback** (or, on a Proxmox app VM, on the VM IP for the bastion only).
   Admin ports — nREPL 4050, CouchDB 5984/5986 — are bound to `127.0.0.1` everywhere; use an SSH tunnel.
   Single source: `lib/vlic_runner_makefile.sh`.
2. **One firewall, iptables, for every host type**: `2_infrastructure/setup_firewall.sh`
   (profiles `proxmox`, `bastion`, `app-vm`, `docker-public`). ufw is gone — it does not see
   Docker-published ports. The script manages `DOCKER-USER`, covers IPv6, applies with automatic
   rollback and persists via `rocklog-firewall.service` instead of `netfilter-persistent`.
3. **Secrets never on the command line, in world-readable files or in logs.**

## Findings

| # | Sev. | Finding | Where | Status |
|---|------|---------|-------|--------|
| 1 | critical | nREPL (4050) and CouchDB (5984) published on all interfaces; README told to `ufw allow 18080:18090` / `28080:28090` | `create_makefile.sh`, `2_create_makefile.sh`, `restrict.sh`, `3_vm_provissioning/README.md` | **fixed** — `ADMIN_BIND=127.0.0.1` in the shared generator; firewall drops the rest |
| 2 | critical | `chmod 666 /var/run/docker.sock` — every local user/process becomes root | `2_infrastructure/README.md` | **fixed** — removed, warning added |
| 3 | high | `setup_firewall.sh` flushed all tables incl. `nat` (kills Docker port mappings and VM NAT), no IPv6 rules (IPv6 wide open), 8006 open to the world, lockout-prone sequential apply, `netfilter-persistent` restores stale Docker rules | `2_infrastructure/setup_firewall.sh` | **fixed** — rewritten (see principle 2); 8006 only from `ADMIN_SOURCES` |
| 4 | high | Backups: `umask 000`, mount dir `chmod 4777`, sshfs `allow_other` — any local user can read/alter the off-site backups; `rm -R` on the mount dir after a possibly failed unmount deletes remote backups | `backup-sshfs/do_backup_for_system.sh`, `backup_restore/restore_from_ftp_using_rsync.sh` | **fixed** — `umask 077`/`022`, mount dir 700, no `allow_other`, `rmdir` only |
| 5 | high | Backup storage password passed as `-p` (visible in `ps`, crontab) | same | **partly** — `-P <file>` added; switch crontabs to `-P` or, better, SSH keys for the storage box |
| 6 | high | CircleCI key inlined in the Makefile (world-readable), printed by make into the supervisor log (`curl -H "Circle-Token: …"`), passed as argv, temp file in `/tmp` | Makefile generators | **fixed** — `.circleci_apikey` (600), recipe silenced (`@`), key via env/stdin, `mktemp`; existing inline keys are migrated |
| 7 | medium | Cloud-init snippet with the root password in clear text, world-readable in `/var/lib/vz/snippets`; password echoed at the end of provisioning | `provision_vm.sh`, `recreate_cloudinit_script.sh` | **fixed** — `chmod 600`, not printed. Still on argv (`--password`) |
| 8 | medium | Proxmox node TLS private key copied to the internet-facing bastion | `copy_ssl_to_bastian.sh` | open — use a separate certificate for the bastion |
| 9 | medium | Docker daemon default bind `0.0.0.0` | `docker-only/5_storage_setup/configure_docker_storage.sh` | **fixed** — `"ip": "127.0.0.1"` in `daemon.json` |
| 10 | medium | `NOPASSWD` sudo for `docker` and membership in `docker` group = passwordless root | `docker-only/1_host_setup/create_non_root_user.sh`, `deb_cloud_init/cloudinit_postinstall.sh` (`NOPASSWD: ALL`) | open — decide deliberately; restrict to admin accounts |
| 11 | medium | Terraform sample: `root@pam` password auth, `pm_tls_insecure = true` | `main.tf` | open — use an API token (`pm_api_token_id`/`_secret` from variables) and the node's CA |
| 12 | low | `StrictHostKeyChecking=no` + `UserKnownHostsFile=/dev/null` (MITM possible) | `fix_vm_dns.sh` | open |
| 13 | low | `lein` and OpenTofu installer downloaded without checksum verification | `restrict.sh`, `setup_bastion_host.md` | open |
| 14 | low | Image registry `hub5.planet-rocklog.com:5000` — verify TLS + authentication | supervisor template in `restrict.sh` | open — verify |
| 15 | info | `provision_vm.sh` and `recreate_cloudinit_script.sh` share ~300 lines of cloud-init script | | open — extract into `lib/` like the Makefile |
| 16 | critical | CVE-2026-98432 (2026-10): remote use-after-free in the Linux IPv4 TCP handshake, triggered by SYNs with IP options; kernels ≥ 4.4 | every host kernel (VMs, Proxmox nodes, public hosts) | **mitigated** — `ROCKLOG-RAW` drops IPv4 TCP with options on all profiles; **fixed on hub22, hub23** — Proxmox kernel ≥ 7.0.14-25-pve (PSA-2026-00080-1; since 2026-12-26 hub22 7.0.14-35, hub23 7.0.14-36); **open** — VMs and public hosts: fixed kernel + reboot (Debian 12 ≥ 6.1.190-1, 13 ≥ 6.12.113-1; the #22 minimums are higher and cover this) |
| 17 | critical | CVE-2026-109518 (2026-11, DSA-6607-1 / DLA-4880-1): APT can be made to install a swapped package as root by an attacker in the network path; the README configured all Debian and Proxmox mirrors over plain `http://` | every Debian/Proxmox host | **fixed on hub22, hub23** — apt 3.0.4, Debian mirrors on https (2026-11-20); README now uses https `*.sources` (Proxmox no-subscription stays http, see README); new VMs upgrade apt first. **open** — VMs and public hosts: apt ≥ 3.0.4 (13) / ≥ 2.6.2 (12) |
| 18 | high | Proxmox VE 8 (Debian 12) end of life 2026-08-31; README installed PVE 8.3.5 with `bookworm`/`ceph-quincy` repositories | README, Proxmox nodes | **fixed** — hub22, hub23 run PVE 9.3.1 (2026-12-26); README describes PVE 9, deb822 repositories, enterprise vs. no-subscription and the 8 → 9 upgrade. hub22 had a stale active `ceph-quincy bookworm` repo, replaced by `ceph-squid trixie` |
| 19 | high | Debian 13 kernel (DSA-6628-1, linux 6.12.117-1: LPE/DoS/info leak) and nginx (DSA-6642-1, 1.26.3-3+deb13u11: RCE, DoS, client-cert bypass) | Debian 13 VMs, bastion, hosts with distro nginx | open — `apt-get full-upgrade` + reboot per VM/host; not relevant on the Proxmox nodes themselves (Proxmox kernel, no distro nginx) |
| 20 | medium | VM template image pinned to `debian-12-generic-amd64-20250416`; first boot ran `apt-get upgrade`, which holds back new kernel ABIs | `provision_vm.sh`, `recreate_cloudinit_script.sh`, Terraform sample | **fixed** — Debian 13 `latest` cloud image, verified against `SHA512SUMS` and cached by checksum; first boot upgrades apt, then `full-upgrade`; reboot listed as next step |
| 21 | high | hub23 ran a hand-written iptables ruleset: IPv6 policy `ACCEPT` (22, 111, 3128, 5201, 8006 open over IPv6), 8006/80/443 open to any source, stale rules (3189, TCP 60000–61000) | hub23 | **fixed** — `setup_firewall.sh proxmox --install` (2026-11-20); no global IPv6 address, so not reachable from the internet before either |
| 22 | critical | CVE-2026-139281 (published 2026-11-30, CVSS 9.1): Linux netfilter conntrack IPv6 reassembly truncates the fragment offset (`u8`), so crafted IPv6 fragments bypass stateful firewall rules; 21 years old. Fixed in Debian by **DSA-6716-1 (2026-12-16)**: 13 ≥ 6.12.122-1, 12 ≥ 6.1.195-1 (or the `linux-6.12` backport ≥ 6.12.122-1~deb12u1); 14/sid ≥ 7.3.6-1. Proxmox: `proxmox-kernel` ≥ 7.0.14-31-pve or ≥ 7.3.6-1-pve (Proxmox staff in the forum; no PSA found) | every host with a global IPv6 address that relies on `ip6tables` conntrack rules | **fixed on hub22, hub23** — 7.0.14-35-pve / 7.0.14-36-pve, rebooted, seen 2026-12-26. **mitigated** — `setup_firewall.sh` drops all IPv6 fragments before defragmentation (nft table `ip6 rocklog_frag`, priority −450, `IPV6_FRAG_GUARD`). **open** — VMs, bastion, public hosts: `apt-get full-upgrade` + reboot; `security_status.sh` now FAILs on a running kernel below the minimum. Keep the guard until every host passes, then `IPV6_FRAG_GUARD=no` may be considered. Hosts without global IPv6 (hub23) were not reachable this way |
| 23 | critical | Proxmox PSA-2026-00103-1 (2026-11): pre-auth root RCE via nfsd | Proxmox nodes | **fixed** — hub22 and hub23 run `pve-manager` 9.3.1 with kernel 7.0.14-35-pve / 7.0.14-36-pve, rebooted (node summaries, 2026-12-26). Fix as done: `apt-get dist-upgrade` to `pve-manager` ≥ 9.2.29 and the fixed `proxmox-kernel`, reboot (README, "Keeping a node patched"); check with `pveversion -v`. The `proxmox` firewall profile already drops NFS (2049, 111) from everything but `CLUSTER_SOURCES` |
| 24 | high | DSA-6688-1 and DSA-6716-1 linux (2026-12-07, 2026-12-16; large batches: privilege escalation, DoS, information leaks; 6716-1 also fixes #22) and DSA-6682-1 openssl (2026-12-04; DoS, information disclosure) | Debian 12/13 VMs, bastion, public hosts; container images on Debian bases at the next rebuild. Not the Proxmox nodes' kernel (Proxmox kernel, see PSA) | **open** — per host `apt-get full-upgrade`, reboot in a maintenance window (kernel; also restarts every OpenSSL user such as nginx and sshd). Before/after: `6_operations/security_status.sh --refresh`. The same run closes the VM parts of #16, #17, #19, #22 and #25 |
| 25 | high | DSA-6727-1 sudo (2026-12-21, Debian 13): local privilege escalation past site defaults (CVE-2026-155918), unauthenticated remote crash of `sudo_logsrvd` (CVE-2026-149763, CVE-2026-150135), a `sudoedit` path issue | Debian 13 VMs, bastion, public hosts; more weight where `NOPASSWD` sudo exists (#10). We do not run `sudo_logsrvd`. Not the Proxmox nodes' concern beyond their own package update | **open** — part of the #24 `apt-get full-upgrade` (no reboot needed for sudo). No `MIN_*` in the script: sources disagree on the fixed version (`+deb13u7` vs `+deb13u8`); the script's pending-security-upgrades check catches it |
| 26 | critical | Proxmox PSA-2026-00144-1 / CVE-2026-157312 (2026-12-22, CVSS 9.9): escape from the VM console (spiceterm/vncterm) to root on the host for users holding `VM.Console`; PSA-2026-00140-1 / -00141-1 (2026-12-21/22): PAM error handling could hand out a ticket for any enabled PAM user, and passwordless PAM accounts accepted any password; PSA-2026-00130-1: users allowed stateful snapshots and guest config changes could get root on the host (qemu-server) | Proxmox nodes | **fixed on hub22, hub23** — `pveversion -v` of 2026-12-28 on both: spiceterm 3.4.3, vncterm 1.9.3, libpve-access-control 9.2.6, qemu-server 9.2.26. Port 8006 only reachable from `ADMIN_SOURCES` (#3, #21) before that. Keep `VM.Console`, `VM.Snapshot` and `VM.Config.*` with admins; no PAM account without a password. `security_status.sh` checks the four minimums (`MIN_PVE_PKGS`); for qemu-server sources name 9.2.25 and 9.2.26, the script requires 9.2.26. hub22 trails hub23 on pve-qemu-kvm (11.1.3-5 vs -7), libpve-guest-common-perl and proxmox-backup-client (no advisory known): next routine `dist-upgrade`; running VMs use the new QEMU only after a stop/start or migration |

## Checking a host

Test of the script's verdicts against stubbed host states (no root, changes nothing):
`6_operations/test/security_status_test.sh`.

`6_operations/security_status.sh [--refresh]` (read-only, as root) reports pending security upgrades,
whether the running kernel is the newest installed one, the apt / `pve-manager` / Proxmox package (#26) / Proxmox kernel
minimums from the table above, the firewall guards (IPv4 IP options, IPv6 fragments on hosts with a
global IPv6 address), services still running replaced libraries, and TCP ports listening on
non-loopback addresses. Exit code 0 = OK, 1 = at least one FAIL, 2 = only warnings. When a new
advisory raises a minimum, update the `MIN_*` variables at the top of the script together with this
table.

## Rolling out on existing hosts

Per host, as root (the firewall rolls back by itself if the confirmation from a second SSH session
does not come within 60 s):

```bash
# 1. Regenerate the Makefile (keeps the CircleCI key), then restart the containers via supervisor
CIRCLECI_APIKEY=… 3_vm_provissioning/create_makefile.sh <vm_ip>          # Proxmox app VM
public_cloud_vm_provisioning/2_create_makefile.sh                         # public host, on the host
# 2. Firewall, replacing ufw / the old iptables script
ADMIN_SOURCES="…" [BASTION_SOURCES="…"] 2_infrastructure/setup_firewall.sh <profile> --install --disable-ufw
apt purge ufw
# 3. Verify: host state, then from outside: only 22 (admin sources), 80/443 (+ profile ports) reachable
#    -> full procedure with expected results: 2_infrastructure/README.md, "Verify the firewall"
nmap -Pn -p- <ipv4>;  nmap -6 -Pn -p- <ipv6>
```

Hosts that run an existing Makefile in a different directory (e.g. hub16 in
`/home/lambdaroyal-anon/planetrocklog`) use `VLIC_RUNNER_DIR=<dir> 2_create_makefile.sh`.
