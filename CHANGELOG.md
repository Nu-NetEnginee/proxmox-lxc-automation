# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.2.0] - 2026-12-24

### Changed
- Scripts 01 and 02 ask for per-container values at runtime; passwords are no longer stored in files.
- All script prompts and comments are in English.
- `patch-existing-fleet.sh` asks for the Webmin subnet and a confirmation before changing containers.

### Fixed
- SSH host keys are regenerated for each cloned container.
- Exit status and temporary file cleanup in script 01.
- Syntax and HTTP code output in `check-webmin.sh`.
- `tune-host-swap.sh` no longer fails when `/etc/sysctl.conf` is absent (Debian 13).
- Script 02 no longer evaluates container data on the host.

## [1.1.1] - 2026-12-10

### Fixed
- **Systemd `ssh.socket` Port Binding Conflict:** Updated `02-harden-upgrade-ct.sh` to stop `ssh.service` prior to restarting `ssh.socket` (with automatic fallback to `ssh.service`), preventing `Socket service ssh.service already active, refusing` failures.
- **Apache MPM Transition Restart:** Replaced `systemctl restart apache2` with an explicit `stop` -> `start` sequence in `02-harden-upgrade-ct.sh` to avoid worker socket collisions when switching from `mpm_prefork` to `mpm_event`.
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