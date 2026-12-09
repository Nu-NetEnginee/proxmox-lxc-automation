# Security Design & Threat Model

This document outlines the security engineering decisions behind `proxmox-lxc-automation` to prevent credential exposure, configuration drift, and post-exploitation lateral movement.

## 1. Threat Mitigations During Provisioning

### Avoiding Process Table Credential Exposure
Passing passwords via CLI arguments (`pct exec <ctid> -- chpasswd ...`) exposes plaintext secrets in host process listings (`ps aux`) and audit logs.
* **Mitigation:** `01-provision-lxc.sh` generates a `mktemp` file restricted to `chmod 600`, transfers it into the container's volatile `tmpfs` (`/run/ct-provision-secrets`) via `pct push`, sources the variables in memory, and guarantees deletion on both host and guest using `trap ... EXIT` even if an intermediate command fails.

### SQL Injection & Special Character Safety
Complex passwords containing quotes (`'`, `"`), backslashes (`\`), or dollar signs (`$`) frequently break inline SQL queries or trigger unintended shell expansion.
* **Mitigation:** Passwords are encoded into raw hexadecimal strings on the host side (`od -An -tx1`) and decoded inside MariaDB using `QUOTE(CONVERT(0x<HEX> USING utf8mb4))` within prepared statements.

### Concurrency & Destructive Overwrite Protection
Running provisioning scripts concurrently or mistyping an active `CTID` can corrupt an existing production container.
* **Mitigation:** The script verifies `pct status "$CTID"` before cloning, validates IPv4 CIDR/gateway alignment mathematically, and acquires a non-blocking file descriptor lock (`/run/lock/ct-provision-${CTID}.lock`) via `flock -n`.

## 2. Three-Tier Privilege Separation

| Tier | Identity | Scope & Restrictions |
| :--- | :--- | :--- |
| **Tier 1: Emergency Root** | `root` (OS & MariaDB) | Remote SSH login completely disabled (`PermitRootLogin no`). Accessible only via Proxmox host console (`pct enter`) or local `sudo`. MariaDB root credentials stored in `/root/.my.cnf` (`chmod 600`). |
| **Tier 2: Human Admin** | `vps-<hostname>` | Sole user permitted in `AllowUsers` for SSH. Granted `sudo` and `www-data` group membership for deployment and maintenance. |
| **Tier 3: Web Runtime** | `www-data` | Non-login service account running Apache2 and PHP 8.6 with shell execution primitives disabled (`exec`, `shell_exec`, `system`, `passthru`, `proc_open`, `popen`). |

## 3. Defense-in-Depth Post-Hardening Controls

* **Network Perimeter:** UFW enforces a default-deny inbound policy, exposing only HTTP (`80`), HTTPS (`443`), the custom SSH port, and restricting management panel traffic (`WEBMIN_PORT`) to trusted management CIDRs.
* **Automated Brute-Force Containment:** Fail2ban monitors `systemd` journal / `auth.log` for SSH (`maxretry = 3`, `bantime = 2h`) alongside Apache authentication error logs.
* **Kernel & Patch Hygiene:** Applies anti-spoofing (`rp_filter = 1`), disables ICMP redirects via `/etc/sysctl.d/99-lxc-hardening.conf`, and activates `unattended-upgrades` for automated security patching.