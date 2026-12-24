#!/usr/bin/env bash
cat << 'EOF' > /tmp/patch-existing-fleet.sh
#!/usr/bin/env bash
set -uo pipefail

# ==============================================================================
# Ops Fleet Patch: Retrofit Memory Limits & Webmin/SSH Hardening to LXC Fleet
# ==============================================================================
EXCLUDE_CTIDS="9000"
PATCH_STOPPED=0
PHP_FPM_MAX_CHILDREN="6"
MARIADB_BUFFER_POOL="128M"
JOURNAL_MAX_USE="100M"

[[ $EUID -eq 0 ]] || { echo "[ERROR] Run as root on the Proxmox VE host."; exit 1; }

is_excluded() {
  local target="$1"
  for ex in $EXCLUDE_CTIDS; do
    [[ "$target" == "$ex" ]] && return 0
  done
  return 1
}

ask() {
  local v=""
  while [[ -z "$v" ]]; do read -rp "$2: " v || exit 1; done
  printf -v "$1" '%s' "$v"
}
echo "WARNING: this script changes ALL running containers."
ask WEBMIN_ALLOW_CIDR "Subnets allowed to reach Webmin (space-separated)"
python3 -c 'import sys,ipaddress; [ipaddress.ip_network(x, strict=False) for x in sys.argv[1].split()]' \
  "$WEBMIN_ALLOW_CIDR" 2>/dev/null || { echo "[ABORT] Invalid subnet format."; exit 1; }
ask CONFIRM "Type YES to continue"
[[ "$CONFIRM" == "YES" ]] || { echo "Cancelled."; exit 1; }

printf "%-6s %-18s %-12s %-12s %-28s\n" "CTID" "HOSTNAME" "RAM_BEFORE" "RAM_AFTER" "STATUS"
printf "%-6s %-18s %-12s %-12s %-28s\n" "----" "--------" "----------" "---------" "------"

mapfile -t CT_LIST < <(pct list | awk 'NR>1 {print $1}' | sort -n)

for ct in "${CT_LIST[@]}"; do
  cfg=$(pct config "$ct" 2>/dev/null || true)
  name=$(awk -F': ' '/^hostname:/{print $2}' <<< "$cfg")

  if grep -qE '^(template: 1|lock:)' <<< "$cfg" || is_excluded "$ct"; then
    printf "%-6s %-18s %-12s %-12s %-28s\n" "$ct" "${name:-N/A}" "-" "-" "SKIPPED (locked/template)"
    continue
  fi

  status=$(pct status "$ct" | awk '{print $2}')
  was_stopped=0

  if [ "$status" != "running" ]; then
    if [ "$PATCH_STOPPED" -eq 1 ]; then
      was_stopped=1
      pct start "$ct" >/dev/null 2>&1 || {
        printf "%-6s %-18s %-12s %-12s %-28s\n" "$ct" "${name:-N/A}" "-" "-" "FAILED (start error)"
        continue
      }
      for _ in $(seq 1 20); do pct exec "$ct" -- true 2>/dev/null && break; sleep 1; done
    else
      printf "%-6s %-18s %-12s %-12s %-28s\n" "$ct" "${name:-N/A}" "-" "-" "SKIPPED ($status)"
      continue
    fi
  fi

  ram_before=$(pct exec "$ct" -- free -m 2>/dev/null | awk '/^Mem:/{print $3"MB"}')

  if pct exec "$ct" -- env \
    WEBMIN_ALLOW_CIDR="$WEBMIN_ALLOW_CIDR" \
    PHP_FPM_MAX_CHILDREN="$PHP_FPM_MAX_CHILDREN" \
    MARIADB_BUFFER_POOL="$MARIADB_BUFFER_POOL" \
    JOURNAL_MAX_USE="$JOURNAL_MAX_USE" \
    bash -s << 'INNER_EOF'
set -Eeuo pipefail

# 1. Webmin Hardening & Memory Reduction (Disable Perl Preload)
if [ -f /etc/webmin/miniserv.conf ]; then
  sed -i '/^allow=/d; /^preload=/d; /^denyusers=/d' /etc/webmin/miniserv.conf
  {
    echo "allow=127.0.0.1 ${WEBMIN_ALLOW_CIDR}"
    echo "denyusers=root"
    echo "preload="
  } >> /etc/webmin/miniserv.conf
  systemctl restart webmin 2>/dev/null || true
fi

# 2. Top-Priority SSH Include Alignment
if [ -f /etc/ssh/sshd_config ] && [ -d /etc/ssh/sshd_config.d ]; then
  sed -i '/^Include \/etc\/ssh\/sshd_config\.d\/\*\.conf/d' /etc/ssh/sshd_config
  sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
  sshd -t 2>/dev/null && systemctl reload ssh 2>/dev/null || true
fi

# 3. PHP 8.6 FPM Ondemand Cap & Purge Leftover PHP 8.4
FPM_POOL="/etc/php/8.6/fpm/pool.d/www.conf"
if [ -f "$FPM_POOL" ]; then
  sed -i -E \
    -e 's/^;?pm\s*=.*/pm = ondemand/' \
    -e "s/^;?pm\.max_children\s*=.*/pm.max_children = ${PHP_FPM_MAX_CHILDREN}/" \
    -e 's/^;?pm\.process_idle_timeout\s*=.*/pm.process_idle_timeout = 10s/' \
    -e 's/^;?pm\.max_requests\s*=.*/pm.max_requests = 500/' \
    "$FPM_POOL"
  if php-fpm8.6 -t >/dev/null 2>&1; then
    systemctl restart php8.6-fpm
    DEBIAN_FRONTEND=noninteractive apt-get purge -y 'php8.4-*' >/dev/null 2>&1 || true
    DEBIAN_FRONTEND=noninteractive apt-get autoremove -y >/dev/null 2>&1 || true
  fi
fi

# 4. MariaDB Memory Cap
if [ -d /etc/mysql/mariadb.conf.d ] && systemctl is-active --quiet mariadb 2>/dev/null; then
  cat > /etc/mysql/mariadb.conf.d/99-lxc-memory.cnf << MDB
[mysqld]
innodb_buffer_pool_size = ${MARIADB_BUFFER_POOL}
max_connections = 30
table_open_cache = 128
tmp_table_size = 16M
max_heap_table_size = 16M
performance_schema = OFF
MDB
  systemctl restart mariadb
fi

# 5. Journald Size Limit
mkdir -p /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/99-lxc-limit.conf << JRN
[Journal]
SystemMaxUse=${JOURNAL_MAX_USE}
RuntimeMaxUse=50M
JRN
systemctl restart systemd-journald 2>/dev/null || true
INNER_EOF
  then
    sleep 1
    ram_after=$(pct exec "$ct" -- free -m 2>/dev/null | awk '/^Mem:/{print $3"MB"}')
    if [ "$was_stopped" -eq 1 ]; then
      pct shutdown "$ct" --timeout 30 >/dev/null 2>&1 || pct stop "$ct" >/dev/null 2>&1 || true
      printf "%-6s %-18s %-12s %-12s %-28s\n" "$ct" "${name:-N/A}" "${ram_before:-N/A}" "${ram_after:-N/A}" "PATCHED (re-stopped)"
    else
      printf "%-6s %-18s %-12s %-12s %-28s\n" "$ct" "${name:-N/A}" "${ram_before:-N/A}" "${ram_after:-N/A}" "PATCHED (running)"
    fi
  else
    [ "$was_stopped" -eq 1 ] && pct stop "$ct" >/dev/null 2>&1 || true
    printf "%-6s %-18s %-12s %-12s %-28s\n" "$ct" "${name:-N/A}" "${ram_before:-N/A}" "-" "FAILED (check CT)"
  fi
done
EOF
bash /tmp/patch-existing-fleet.sh && rm -f /tmp/patch-existing-fleet.sh
