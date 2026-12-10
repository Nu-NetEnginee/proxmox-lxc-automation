# Proxmox LXC DevSecOps Automation Toolkit

Standardized, idempotent provisioning, runtime migration, memory optimization, layered OS hardening, and fleet compliance auditing for Debian 13 (Trixie) LXC containers on Proxmox VE.

## Repository Structure

```text
proxmox-lxc-automation/
├── .github/
│   └── workflows/
│       └── shellcheck.yml            # CI static analysis pipeline (unwraps heredocs)
├── docs/
│   └── SECURITY-DESIGN.md            # Threat model & privilege separation architecture
├── scripts/
│   ├── provisioning/
│   │   ├── 01-provision-lxc.sh       # LXC cloning, network/searchdomain, user/MariaDB isolation, Apache vhost
│   │   └── 02-harden-upgrade-ct.sh   # PHP-FPM 8.6 + MPM Event migration, memory caps, UFW, Fail2ban, SSH, Webmin
│   └── ops/
│       ├── audit-php-webmin.sh       # Fleet-wide PHP runtime & Webmin version compliance scanner
│       ├── check-webmin.sh           # Fleet-wide Webmin service & HTTP/HTTPS endpoint health check
│       ├── patch-existing-fleet.sh   # Retrofit memory limits & Webmin/SSH hardening to running containers
│       └── tune-host-swap.sh         # Host vm.swappiness tuning & staggered LXC boot ordering
├── CHANGELOG.md
├── LICENSE
└── README.md
```

## Golden Template Prerequisites (`TEMPLATE_ID=9000`)

Before running `01-provision-lxc.sh`, ensure your base Debian 13 LXC template (`9000`) includes:
- **Packages:** `apache2`, `mariadb-server`, `webmin`, `php8.4-cli`, `php8.4-fpm` (with Sury PHP repository configured for PHP `8.6` upgrades), `curl`, `python3`, `sudo`.
- **Baseline Admin User:** `vps-debian13` (automatically renamed to `vps-<hostname>` in both Linux and Webmin ACLs during provisioning).

## Architecture & Key Capabilities

- **Clean DNS & FQDN Isolation (`-searchdomain`):** Overrides container `searchdomain` with `BASE_DOMAIN` during `pct set` so cloned containers never inherit stale template search domains.
- **High-Performance, Low-Footprint Web Runtime:** Replaces legacy `mod_php` (`mpm_prefork`) with asynchronous Apache `mpm_event` + `php8.6-fpm` (`pm = ondemand`), caps MariaDB InnoDB buffer pool (`128M`) and `systemd-journald` disk usage (`100M`), and disables Webmin Perl preloading for high-density LXC hosts.
- **Three-Tier Privilege Separation:** Blocks `root` from both SSH (`PermitRootLogin no`) and Webmin (`denyusers=root`), restricts SSH to `vps-<hostname>`, and isolates database credential injection via hex-encoded prepared statements.
- **Conflict-Free Socket & MPM Restarts:** Stops `ssh.service` before rebinding `/etc/systemd/system/ssh.socket.d/override.conf` (with automatic fallback to `ssh.service`) and performs a clean `stop` -> `start` cycle on `apache2` during MPM transitions.
- **Subnet-Scoped Network Perimeter:** Enforces default-deny UFW ingress and Webmin `allow=` IP filtering for trusted management CIDRs (`SSH_ALLOW_CIDR` and `WEBMIN_ALLOW_CIDR`).

## Usage

All scripts use outer `cat << 'EOF'` wrappers so they can be executed directly from the Proxmox VE host CLI or pasted cleanly into the Proxmox Web Shell (`xterm.js`).

### 1. Provision a New Container
Edit the configuration variables at the top of `scripts/provisioning/01-provision-lxc.sh` (`TEMPLATE_ID`, `CTID`, `CT_HOSTNAME`, `CT_IP`, `CT_GW`, `BASE_DOMAIN`, and replace all `CHANGE_ME_*` passwords), then run on the Proxmox host:

```bash
bash scripts/provisioning/01-provision-lxc.sh
```

### 2. Migrate to PHP 8.6 FPM, Tune Memory & Harden
Set `CTID`, `BASE_DOMAIN`, `SSH_PORT`, `WEBMIN_PORT`, `SSH_ALLOW_CIDR`, `WEBMIN_ALLOW_CIDR`, and optional `SSH_PUBKEY` in `scripts/provisioning/02-harden-upgrade-ct.sh`, then run on the Proxmox host:

```bash
bash scripts/provisioning/02-harden-upgrade-ct.sh
```

### 3. Fleet Operations & Host Tuning
Run operational scripts from the Proxmox VE host as `root`:

```bash
# Audit PHP runtime mode, apt updates, and Webmin version across all containers
bash scripts/ops/audit-php-webmin.sh --no-refresh

# Verify Webmin systemd service and HTTP/HTTPS response codes across all containers
bash scripts/ops/check-webmin.sh

# Retrofit memory limits and Webmin/SSH hardening onto already-running containers
bash scripts/ops/patch-existing-fleet.sh

# Lock host vm.swappiness=1 and standardize staggered container boot delays (backs up configs first)
bash scripts/ops/tune-host-swap.sh
```

## Security & Operational Hygiene

- Never commit production passwords, internal IP ranges, or internal domain names to this repository.
- Rotate all container credentials (`root`, `vps-<hostname>`, and MariaDB accounts) in your password manager immediately after provisioning.
