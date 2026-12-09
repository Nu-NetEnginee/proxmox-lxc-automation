\# Proxmox VE LXC Provisioning \& Hardening Automation



Automated, idempotent, and security-hardened Bash tooling for provisioning Debian 13 LXC containers on Proxmox VE with PHP 8.6, Apache2, MariaDB, and layered defense-in-depth controls.



\## Architecture \& Execution Pipeline



```mermaid

flowchart TD

&#x20;   A\[Start: 01-provision-lxc.sh] --> B{Preflight \& IP/CIDR Check}

&#x20;   B -- Invalid / CTID Exists --> X\[Abort Safely]

&#x20;   B -- Valid --> C\[Acquire flock Concurrency Lock]

&#x20;   C --> D\[Clone LXC Template \& Set Network]

&#x20;   D --> E\[Inject Secrets via Ephemeral /run File chmod 600]

&#x20;   E --> F\[Configure OS Users, Apache2 VHost \& Hex-Encoded MariaDB]

&#x20;   F --> G\[Auto-Shred Secrets via EXIT Trap]

&#x20;   G --> H\[Start: 02-harden-upgrade-ct.sh]

&#x20;   H --> I\[Full System Upgrade \& PHP 8.6 Migration]

&#x20;   I --> J\[Apply Hardening: SSH, UFW, Fail2ban, PHP/Apache \& Sysctl]

&#x20;   J --> K\[Update Proxmox Notes Metadata \& Reboot Verification]

```



\## Repository Structure



```text

proxmox-lxc-automation/

├── .github/

│   └── workflows/

│       └── shellcheck.yml            # Automated static analysis CI on push/PR

├── docs/

│   └── SECURITY-DESIGN.md            # Threat model \& privilege separation architecture

├── scripts/

│   ├── provisioning/

│   │   ├── 01-provision-lxc.sh       # Preflight, clone, ephemeral secret injection \& LAMP setup

│   │   └── 02-harden-upgrade-ct.sh   # PHP 8.6 migration, firewall, IDS \& runtime hardening

│   └── ops/

│       ├── check-webmin.sh           # Fleet-wide Webmin service \& HTTP/HTTPS health audit

│       └── tune-host-swap.sh         # Host vm.swappiness=1 \& staggered LXC boot enforcement

├── .gitignore

├── LICENSE

└── README.md

```



\## Layered Security Controls



| Layer | Control | Implementation Details |

| :--- | :--- | :--- |

| \*\*Execution Safety\*\* | Preflight \& Locking | Validates IPv4 subnet/gateway membership via Python `ipaddress`, prevents CTID collisions, and locks concurrent runs with `flock`. |

| \*\*Secret Handling\*\* | Zero-Leak Transfer | Credentials are written to a `chmod 600` temporary file, pushed into `/run` inside the container, and destroyed automatically via `trap EXIT`. |

| \*\*Database\*\* | Hex-Encoded SQL | Passwords are converted to hexadecimal (`CONVERT(0x... USING utf8mb4)`) inside `PREPARE` statements to eliminate shell/SQL escaping bugs. |

| \*\*Access Control\*\* | SSH \& Webmin Hardening | Enforces `PermitRootLogin no`, `MaxAuthTries 3`, `AllowUsers vps-<hostname>`, custom SSH port, and subnet-restricted Webmin ACLs. |

| \*\*Network \& IDS\*\* | UFW \& Fail2ban | Default-deny inbound firewall with dedicated Fail2ban jails monitoring both SSH and Apache authentication logs. |

| \*\*Web Runtime\*\* | PHP 8.6 \& Apache2 | Disables dangerous shell functions (`exec`, `shell\_exec`, `system`, `passthru`), sets `expose\_php = Off`, `ServerTokens Prod`, and security headers. |

| \*\*Maintenance\*\* | Patch \& Metadata Sync | Enables `unattended-upgrades` and writes live software inventory + changelog directly into Proxmox CT Notes. |



\## Usage



\### 1. Provision \& Harden a New Container

Edit the configuration variables at the top of `scripts/provisioning/01-provision-lxc.sh` and `scripts/provisioning/02-harden-upgrade-ct.sh`, then execute sequentially on the Proxmox VE host:



```bash

chmod +x scripts/provisioning/\*.sh scripts/ops/\*.sh



\# Step 1: Clone, configure network, users, database, and virtual host

./scripts/provisioning/01-provision-lxc.sh



\# Step 2: Upgrade OS, migrate PHP 8.6, and enforce security hardening

./scripts/provisioning/02-harden-upgrade-ct.sh

```



\### 2. Fleet Operations \& Host Tuning

```bash

\# Audit Webmin status and endpoint reachability across all LXC containers

./scripts/ops/check-webmin.sh



\# Optimize Proxmox host swappiness and standardize container boot order

./scripts/ops/tune-host-swap.sh

```



\## License

Distributed under the MIT License. See `LICENSE` for details.

