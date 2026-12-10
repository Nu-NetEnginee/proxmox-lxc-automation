#!/usr/bin/env bash
cat << 'EOF' > /tmp/02-harden-upgrade-ct.sh
#!/usr/bin/env bash
set -Eeuo pipefail

# ==============================================================================
# Script 02: PHP 8.6 FPM (MPM Event) Migration, Memory Tuning & Layered Hardening
# ==============================================================================
CTID="101"
BASE_DOMAIN="example.com"
SSH_PORT="2222"
WEBMIN_PORT="10000"
SSH_ALLOW_CIDR="10.0.0.0/8"
WEBMIN_ALLOW_CIDR="10.10.0.0/16 192.168.100.0/24"
SSH_PUBKEY=""

# Per-Container Memory & Disk Footprint Targets (Sized for 25+ CTs on 30GB Host)
PHP_MEMORY_LIMIT="256M"
PHP_FPM_MAX_CHILDREN="6"
MARIADB_BUFFER_POOL="128M"
JOURNAL_MAX_USE="100M"

# --- Internal Execution Logic (Do Not Edit Below) ---
pct status "$CTID" >/dev/null 2>&1 || { echo "[ABORT] CTID $CTID not found."; exit 1; }
CT_HOSTNAME=$(pct config "$CTID" | awk -F': ' '/^hostname:/{print $2}')
IP_ONLY=$(pct config "$CTID" | awk -F'ip=' '/^net0:/{split($2,a,"/"); print a[1]}')
CT_DOMAIN="${CT_HOSTNAME}.${BASE_DOMAIN}"
NEW_USER="vps-${CT_HOSTNAME}"

if pct exec "$CTID" -- env \
  DEBIAN_FRONTEND=noninteractive \
  CT_DOMAIN="$CT_DOMAIN" \
  NEW_USER="$NEW_USER" \
  SSH_PORT="$SSH_PORT" \
  WEBMIN_PORT="$WEBMIN_PORT" \
  SSH_ALLOW_CIDR="$SSH_ALLOW_CIDR" \
  WEBMIN_ALLOW_CIDR="$WEBMIN_ALLOW_CIDR" \
  SSH_PUBKEY="$SSH_PUBKEY" \
  PHP_MEMORY_LIMIT="$PHP_MEMORY_LIMIT" \
  PHP_FPM_MAX_CHILDREN="$PHP_FPM_MAX_CHILDREN" \
  MARIADB_BUFFER_POOL="$MARIADB_BUFFER_POOL" \
  JOURNAL_MAX_USE="$JOURNAL_MAX_USE" \
  PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  bash -s << 'INNER_EOF'
set -Eeuo pipefail
systemctl stop apt-daily.service apt-daily-upgrade.service unattended-upgrades 2>/dev/null || true
while pgrep -x 'dpkg|apt|apt-get|unattended-upgr' >/dev/null; do sleep 2; done

# 1. Full System Update & PHP 8.6 FPM Migration
dpkg --configure -a --force-confdef --force-confold
apt-get update
apt-get full-upgrade -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold"

mapfile -t PHP86_EXT < <(
  dpkg -l 'php8.4-*' 2>/dev/null |
  awk '/^ii/{print $2}' |
  sed 's/^php8\.4-/php8.6-/' |
  xargs -r apt-cache show --no-all-versions 2>/dev/null |
  awk '/^Package:/{print $2}' |
  sort -u
)
apt-get install -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
  php8.6-cli php8.6-fpm "${PHP86_EXT[@]}" ufw fail2ban unattended-upgrades

update-alternatives --set php /usr/bin/php8.6
php-fpm8.6 -t

# Disable mod_php & enforce Apache MPM Event + PHP-FPM 8.6
for mod in php8.4 php8.5 php8.6; do
  a2dismod "$mod" 2>/dev/null || true
done
a2dismod mpm_prefork 2>/dev/null || true
a2enmod mpm_event proxy proxy_fcgi setenvif headers
a2enconf php8.6-fpm
systemctl enable --now php8.6-fpm

# 2. PHP 8.6 FPM Runtime Hardening & Worker Memory Cap
PHP_INI="/etc/php/8.6/fpm/php.ini"
sed -i "s/^;\?upload_max_filesize = .*/upload_max_filesize = 32M/; s/^;\?post_max_size = .*/post_max_size = 32M/; s/^;\?memory_limit = .*/memory_limit = ${PHP_MEMORY_LIMIT}/" "$PHP_INI"
sed -i 's/^;\?expose_php = .*/expose_php = Off/; s/^;\?allow_url_include = .*/allow_url_include = Off/' "$PHP_INI"
sed -i 's/^;\?disable_functions =.*/disable_functions = exec,passthru,shell_exec,system,proc_open,popen,parse_ini_file,show_source/' "$PHP_INI"

FPM_POOL="/etc/php/8.6/fpm/pool.d/www.conf"
if [ -f "$FPM_POOL" ]; then
  sed -i -E \
    -e 's/^;?pm\s*=.*/pm = ondemand/' \
    -e "s/^;?pm\.max_children\s*=.*/pm.max_children = ${PHP_FPM_MAX_CHILDREN}/" \
    -e 's/^;?pm\.process_idle_timeout\s*=.*/pm.process_idle_timeout = 10s/' \
    -e 's/^;?pm\.max_requests\s*=.*/pm.max_requests = 500/' \
    "$FPM_POOL"
fi
php-fpm8.6 -t && systemctl restart php8.6-fpm

# 3. MariaDB & Systemd Journal Memory/Disk Footprint Tuning
mkdir -p /etc/mysql/mariadb.conf.d
cat > /etc/mysql/mariadb.conf.d/99-lxc-memory.cnf <<MDB -p /etc/systemd/journald.conf.d MDB [mysqld] cat innodb_buffer_pool_size="${MARIADB_BUFFER_POOL}" max_connections="30" max_heap_table_size="16M" mkdir performance_schema="OFF" table_open_cache="128" tmp_table_size="16M"> /etc/systemd/journald.conf.d/99-lxc-limit.conf <<JRN 2 JRN RuntimeMaxUse="50M" SystemMaxUse="${JOURNAL_MAX_USE}" [Journal] restart systemctl systemd-journald>/dev/null || true

# 4. Apache2 Security Headers & Server Masking
cat > /etc/apache2/conf-available/security-hardening.conf <<'APACHE'
ServerTokens Prod
ServerSignature Off
TraceEnable Off
Header always set X-Content-Type-Options "nosniff"
Header always set X-Frame-Options "SAMEORIGIN"
Header always set Referrer-Policy "strict-origin-when-cross-origin"
APACHE
a2enconf security-hardening >/dev/null
apachectl configtest

# 5. UFW Firewall Hardening (Scoped SSH & Webmin CIDRs)
[ ! -f /proc/net/if_inet6 ] && sed -i 's/^IPV6=.*/IPV6=no/' /etc/default/ufw
ufw default deny incoming
ufw default allow outgoing
for cidr in $SSH_ALLOW_CIDR; do
  ufw allow from "$cidr" to any port "$SSH_PORT" proto tcp
done
ufw allow 80/tcp
ufw allow 443/tcp
for cidr in $WEBMIN_ALLOW_CIDR; do
  ufw allow from "$cidr" to any port "$WEBMIN_PORT" proto tcp
done
ufw --force enable

# 6. Fail2ban Intrusion Prevention (SSH & Apache Auth)
BACKEND="auto"; [ ! -f /var/log/auth.log ] && BACKEND="systemd"
cat > /etc/fail2ban/jail.local <<F2B "$NEW_USER" "$SSH_PUBKEY" "${USER_HOME}/.ssh" "${USER_HOME}/.ssh/authorized_keys" # & && (Top-Priority --now -Fqx -d: -f6) -n -p 7. Daemon F2B Hardening Include), PASS_AUTH="yes" SSH Socket Systemd USER_HOME="$(getent" Webmin [ [DEFAULT] [apache-auth] [sshd] ]; backend="${BACKEND}" bantime="2h" cut echo enable enabled="true" fail2ban findtime="10m" grep if logpath="/var/log/apache2/*error.log" maxretry="5" mkdir passwd port="http,https" restart systemctl then touch | ||>> "${USER_HOME}/.ssh/authorized_keys"
  chmod 700 "${USER_HOME}/.ssh"
  chmod 600 "${USER_HOME}/.ssh/authorized_keys"
  chown -R "${NEW_USER}:${NEW_USER}" "${USER_HOME}/.ssh"
  PASS_AUTH="no"
fi

mkdir -p /etc/ssh/sshd_config.d
sed -i '/^Include \/etc\/ssh\/sshd_config\.d\/\*\.conf/d' /etc/ssh/sshd_config
sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
sed -i 's/^#*PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config
cat > /etc/ssh/sshd_config.d/99-hardening.conf <<SSH ${NEW_USER} ${PASS_AUTH} ${SSH_PORT} 2 3 30 300 AllowAgentForwarding AllowUsers ClientAliveCountMax ClientAliveInterval LoginGraceTime MaxAuthTries PasswordAuthentication PermitEmptyPasswords PermitRootLogin Port PubkeyAuthentication SSH X11Forwarding if list-unit-files no ssh.socket systemctl yes>/dev/null 2>&1; then
  mkdir -p /etc/systemd/system/ssh.socket.d
  cat > /etc/systemd/system/ssh.socket.d/override.conf <<SOCKET ListenStream="ListenStream=${SSH_PORT}" SOCKET [Socket] daemon-reload enable ssh.socket systemctl>/dev/null 2>&1 || true
fi

if [ -f /etc/webmin/miniserv.conf ]; then
  sed -i '/^allow=/d; /^preload=/d; /^denyusers=/d' /etc/webmin/miniserv.conf
  {
    echo "allow=127.0.0.1 ${WEBMIN_ALLOW_CIDR}"
    echo "denyusers=root"
    echo "preload="
  } >> /etc/webmin/miniserv.conf
fi

# 8. Kernel Sysctl Hardening & Conflict-Free Service Restarts
cat > /etc/sysctl.d/99-lxc-hardening.conf <<SYSCTL --system SYSCTL net.ipv4.conf.all.accept_redirects="0" net.ipv4.conf.all.rp_filter="1" net.ipv4.conf.all.send_redirects="0" net.ipv4.conf.default.accept_redirects="0" net.ipv4.conf.default.rp_filter="1" net.ipv4.icmp_echo_ignore_broadcasts="1" sysctl>/dev/null 2>&1 || true

sshd -t
if systemctl list-unit-files ssh.socket >/dev/null 2>&1; then
  systemctl stop ssh.service 2>/dev/null || true
  if ! systemctl restart ssh.socket 2>/dev/null; then
    systemctl disable --now ssh.socket 2>/dev/null || true
    systemctl enable --now ssh.service
    systemctl restart ssh.service
  fi
else
  systemctl restart ssh
fi

apachectl configtest
systemctl stop apache2 2>/dev/null || true
systemctl start apache2
systemctl restart mariadb webmin
systemctl enable --now unattended-upgrades 2>/dev/null || true

# 9. PHP-FPM Runtime Verification via HTTP & Legacy PHP Cleanup
VERIFY_FILE="/var/www/html/.php-check-$(date +%s).php"
cat > "$VERIFY_FILE" <<'PHP'
<?php
echo PHP_VERSION;
PHP
HTTP_CODE=$(curl -s -o /tmp/php-check.out -w '%{http_code}' -H "Host: ${CT_DOMAIN}" "[http://127.0.0.1/$(basename](http://127.0.0.1/$(basename) "$VERIFY_FILE")")
PHP_VERSION_HTTP=$(cat /tmp/php-check.out 2>/dev/null || true)
rm -f "$VERIFY_FILE" /tmp/php-check.out

echo "HTTP Status : $HTTP_CODE"
echo "PHP Runtime : $PHP_VERSION_HTTP"
[[ "$HTTP_CODE" == "200" ]] || { echo "[ABORT] HTTP check failed with code $HTTP_CODE"; exit 1; }
[[ "$PHP_VERSION_HTTP" == 8.6* ]] || { echo "[ABORT] Unexpected PHP runtime version: $PHP_VERSION_HTTP"; exit 1; }

apt-get purge -y 'php8.4-*' 2>/dev/null || true
apt-get autoremove -y && apt-get clean
rm -f /var/webmin/modules/system-status/* /var/webmin/modules/package-updates/* 2>/dev/null || true
find /etc/webmin /usr/share/webmin -name 'collectinfo.pl' -exec perl {} \; 2>/dev/null || true

cat <<META> /tmp/meta.env
META_OS="$(grep PRETTY_NAME /etc/os-release | cut -d'"' -f2 | sed 's/Debian GNU\/Linux /debian /')"
META_APACHE="$(apache2 -v | head -n1 | sed -E 's|.*Apache/([0-9.]+).*|\1|')"
META_WEBMIN="$(cat /etc/webmin/version 2>/dev/null || dpkg-query -W -f='${Version}' webmin 2>/dev/null)"
META_PHP="$(php -v | head -n1 | awk '{print $2}')"
META_MDB="$(mariadb -NBe 'SELECT VERSION();' | cut -d- -f1)"
META
INNER_EOF
then
  eval "$(pct exec "$CTID" -- cat /tmp/meta.env)"
  pct exec "$CTID" -- rm -f /tmp/meta.env
  # shellcheck disable=SC2154
  PHP_MM=$(echo "$META_PHP" | cut -d. -f1,2)
  # shellcheck disable=SC2154
  MDB_MM=$(echo "$META_MDB" | cut -d. -f1,2)

  # shellcheck disable=SC2154
  pct set "$CTID" -description "* ip address : ${IP_ONLY}
- domain : ${CT_DOMAIN}
- OS : ${META_OS}
- webserver : apache2 (${META_APACHE} MPM Event)
- control panel : webmin (${META_WEBMIN})
- repository php : custom repo php sury ${PHP_MM} (migrated from 8.4, active ${META_PHP} CLI & FPM)
- repository db : custom repo mariadb ${MDB_MM} (active ${META_MDB})

### Changelog
- **$(date +%F):** Initial provisioning (\`${IP_ONLY}\`, domain \`${CT_DOMAIN}\`, admin \`${NEW_USER}\`), full system upgrade, PHP CLI & FPM migration to ${META_PHP} (Apache MPM Event), memory footprint tuning (MariaDB ${MARIADB_BUFFER_POOL}, PHP-FPM ondemand max${PHP_FPM_MAX_CHILDREN}, Webmin preload off), and layered hardening."

  pct reboot "$CTID"
  sleep 3
  for _ in $(seq 1 30); do pct exec "$CTID" -- systemctl is-active --quiet webmin 2>/dev/null && break; sleep 1; done
  pct exec "$CTID" -- bash -c "echo 'Domain     : '\$(hostname -f) && echo 'IP & Mask  : '\$(ip -4 -o addr show eth0 | awk '{print \$4}') && echo 'Sudo User  : '\$(getent group sudo | cut -d: -f4) && echo 'SSH Listen : '\$(ss -lntp | awk '/:${SSH_PORT}/ {print \$4; exit}') && echo 'UFW        : '\$(ufw status | head -n1) && echo 'Fail2ban   : '\$(systemctl is-active fail2ban) && echo 'PHP-FPM    : '\$(systemctl is-active php8.6-fpm) && echo 'Apache MPM : '\$(apachectl -M 2>/dev/null | awk '/mpm_/ {print \$1}') && echo 'Webmin     : '\$(systemctl is-active webmin)"
else
  echo "[FAILED] Check error output above."
fi
EOF
bash /tmp/02-harden-upgrade-ct.sh && rm -f /tmp/02-harden-upgrade-ct.sh
