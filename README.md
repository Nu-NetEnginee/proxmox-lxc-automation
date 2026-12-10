# Proxmox LXC DevSecOps Automation Toolkit

Standardized, idempotent provisioning, runtime migration, layered OS hardening, and fleet compliance auditing for Debian 13 (Trixie) LXC containers on Proxmox VE.

## Repository Structure

```text
proxmox-lxc-automation/
├── .github/
│   └── workflows/               # ShellCheck static analysis CI pipeline
├── scripts/
│   ├── provisioning/
│   │   ├── 01-provision-lxc.sh       # LXC cloning, network/searchdomain config, Tier-2 user & MariaDB isolation, Apache vhost
│   │   └── 02-harden-upgrade-ct.sh   # PHP-FPM 8.6 + Apache MPM Event migration, UFW, Fail2ban, ssh.socket, sysctl
│   └── ops/
│       └── audit-php-webmin.sh       # Fleet-wide PHP runtime & Webmin version compliance scanner
├── CHANGELOG.md
├── README.md
└── SECURITY-DESIGN.md

Architecture & Key CapabilitiesClean DNS & FQDN Isolation (-searchdomain): Explicitly overrides container searchdomain with BASE_DOMAIN during pct set so cloned containers never inherit stale template search domains in /etc/hosts or /etc/resolv.conf.High-Performance Web Runtime (MPM Event + PHP-FPM 8.6): Replaces legacy mod_php and mpm_prefork with asynchronous Apache mpm_event connected to php8.6-fpm over proxy_fcgi, reducing per-connection RAM overhead and enabling HTTP/2 readiness.Conflict-Free Socket & MPM Service Restarts: Stops ssh.service before rebinding /etc/systemd/system/ssh.socket.d/override.conf (with automatic fallback to ssh.service) and performs a clean stop $\rightarrow$ start cycle on apache2 during MPM transitions.Subnet-Scoped Network Perimeter: Enforces default-deny UFW ingress with multi-CIDR allowlists for custom SSH (SSH_ALLOW_CIDR) and Webmin (WEBMIN_ALLOW_CIDR) management interfaces.Automated Runtime Verification & Metadata Sync: Executes an HTTP loopback smoke test confirming PHP 8.6.x FPM execution before updating Proxmox container Notes with live software versions and performing a clean reboot.Fleet Version Auditing: Scans all running containers from the Proxmox host to report active PHP versions, execution mode (FPM vs mod_php), pending apt patches, and upstream Webmin release parity.UsageAll scripts use outer cat << 'EOF' wrappers so they can be executed directly from the Proxmox VE host CLI or pasted cleanly into the Proxmox Web Shell (xterm.js).Step 1: Initial Container ProvisioningEdit the configuration block at the top of scripts/provisioning/01-provision-lxc.sh (TEMPLATE_ID, CTID, CT_HOSTNAME, CT_IP, CT_GW, BASE_DOMAIN, and replace all CHANGE_ME_* credentials), then run on the Proxmox host:Bashbash scripts/provisioning/01-provision-lxc.sh
Step 2: PHP-FPM 8.6 Migration & HardeningSet CTID, BASE_DOMAIN, SSH_PORT, WEBMIN_PORT, SSH_ALLOW_CIDR, and WEBMIN_ALLOW_CIDR in scripts/provisioning/02-harden-upgrade-ct.sh, then run on the Proxmox host:Bashbash scripts/provisioning/02-harden-upgrade-ct.sh
The script verifies HTTP 200 and PHP 8.6.x runtime output, updates the Proxmox container notes, reboots the container, and prints a post-boot health summary (hostname -f, IP/CIDR, sudo admin, SSH listener, UFW, Fail2ban, PHP-FPM, Apache MPM, and Webmin).Step 3: Fleet-Wide PHP & Webmin AuditRun the read-only compliance scanner on the Proxmox host to inspect all containers:Bash# Refresh apt cache inside each running CT before checking
bash scripts/ops/audit-php-webmin.sh

# Fast check using existing local apt metadata
bash scripts/ops/audit-php-webmin.sh --no-refresh
Security & Operational HygieneNever commit production passwords, internal IP ranges, or internal domain names to this repository.Rotate all container credentials (root, vps-<hostname>, and MariaDB accounts) in your enterprise password manager immediately after provisioning.
---

### 2. `CHANGELOG.md`

```markdown
# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.1.1] - 2026-12-10

### Fixed
- **Systemd `ssh.socket` Port Binding Conflict:** Updated `02-harden-upgrade-ct.sh` to stop `ssh.service` prior to restarting `ssh.socket` (with automatic fallback to `ssh.service`), preventing `Socket service ssh.service already active, refusing` failures.
- **Apache MPM Transition Restart:** Replaced `systemctl restart apache2` with an explicit `stop` $\rightarrow$ `start` sequence in `02-harden-upgrade-ct.sh` to avoid worker socket collisions when switching from `mpm_prefork` to `mpm_event`.
- **Template Searchdomain Inheritance:** Added `-searchdomain "$BASE_DOMAIN"` to `pct set` in `01-provision-lxc.sh` so Proxmox populates `/etc/hosts` and `/etc/resolv.conf` with the target domain instead of inheriting stale template domains.

## [1.1.0] - 2026-12-10

### Added
- **Fleet Audit Script (`scripts/ops/audit-php-webmin.sh`):** Scans all Proxmox LXC containers to verify PHP version, runtime mode (`FPM` vs `mod_php`), pending `apt` updates, Webmin service status, and upstream GitHub Webmin release parity (supports `--no-refresh`).
- **Systemd `ssh.socket` Override:** Added `/etc/systemd/system/ssh.socket.d/override.conf` in `02-harden-upgrade-ct.sh` to ensure custom SSH ports bind reliably on Debian 13 socket-activated installations.
- **HTTP PHP-FPM Runtime Verification:** Added an automated loopback HTTP check in `02-harden-upgrade-ct.sh` confirming Apache executes PHP `8.6.x` via FPM before updating Proxmox notes and rebooting.
- **Paste-Safe Heredoc Wrappers:** Wrapped all provisioning and operations scripts in outer `cat << 'EOF'` blocks with isolated inner delimiters (`SECRET_EOF`, `INNER_EOF`) for clean Proxmox Web Shell execution.

### Changed
- **Web Runtime Architecture:** Migrated `02-harden-upgrade-ct.sh` from `mod_php` (`mpm_prefork`) to **Apache `mpm_event` + `php8.6-fpm`**.
- **PHP Hardening Target:** Updated `php.ini` hardening directives (`disable_functions`, `expose_php`, resource limits) to target `/etc/php/8.6/fpm/php.ini`.
- **Scoped UFW Rules:** Replaced broad SSH and Webmin firewall rules with multi-CIDR scoped rules (`SSH_ALLOW_CIDR` and `WEBMIN_ALLOW_CIDR`).
- **Webmin User Migration:** Updated `01-provision-lxc.sh` to rename `vps-debian13` in `/etc/webmin/miniserv.users` via `awk` (`install -m 600`), preserving password hashes and Unix PAM tokens.

## [1.0.0] - 2026-12-09

### Added
- Initial release of two-stage Proxmox LXC provisioning (`scripts/provisioning/01-provision-lxc.sh`) and hardening (`scripts/provisioning/02-harden-upgrade-ct.sh`) scripts.
- ShellCheck CI workflow for automated POSIX/Bash static validation.
- Baseline `README.md` and `SECURITY-DESIGN.md` documentation.