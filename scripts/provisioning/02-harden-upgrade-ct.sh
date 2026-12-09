#!/usr/bin/env bash
set -Eeuo pipefail

# ==============================================================================
# Script 02: PHP 8.6 Migration & Layered OS/Runtime Hardening
# ==============================================================================
CTID="101"
BASE_DOMAIN="example.com"
SSH_PORT="2222"
WEBMIN_PORT="10000"
MGMT_NETWORK="10.10.0.0/16"
WEBMIN_ALLOW_CIDR="10.10.0.0/16 192.168.100.0/24"

# --- Internal Execution Logic (Do Not Edit Below) ---
pct status "$CTID" >/dev/null 2>&1 || { echo "[ABORT] CTID $CTID not found."; exit 1; }
CT_HOSTNAME=$(pct config "$CTID" | awk -F': ' '/^hostname:/{print $2}')
IP_ONLY=$(pct config "$CTID" | awk -F'ip=' '/^net0:/{split($2,a,"/"); print a[1]}')
CT_DOMAIN="${CT_HOSTNAME}.${BASE_DOMAIN}"
NEW_USER="vps-${CT_HOSTNAME}"

if pct exec "$CTID" -- env \
  DEBIAN_FRONTEND=noninteractive \
  NEW_USER="$NEW_USER" \
  SSH_PORT="$SSH_PORT" \
  WEBMIN_PORT="$WEBMIN_PORT" \
  MGMT_NETWORK="$MGMT_NETWORK" \
  WEBMIN_ALLOW_CIDR="$WEBMIN_ALLOW_CIDR" \
  PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  bash -s << 'EOF'
set -Eeuo pipefail
systemctl stop apt-daily.service apt-daily-upgrade.service unattended-upgrades 2>/dev/null || true
while pgrep -x 'dpkg|apt|apt-get|unattended-upgr' >/dev/null; do sleep 2; done

# 1. Full System Update & PHP 8.6 Migration
dpkg --configure -a --force-confdef --force-confold
apt-get update
apt-get full-upgrade -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold"

mapfile -t PHP86_EXT < <(
  dpkg -l 'php8.4-*' 2>/dev/null | awk '/^ii/{print $2}' | sed 's/^php8\.4-/php8.6-/' |
  xargs -r apt-cache show --no-all-versions 2>/dev/null | awk '/^Package:/{print $2}'
)
apt-get install -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
  libapache2-mod-php8.6 php8.6-cli "${PHP86_EXT[@]}" ufw fail2ban unattended-upgrades

update-alternatives --set php /usr/bin/php8.6
for m in /etc/apache2/mods-enabled/php*.load; do [ -e "$m" ] && a2dismod "$(basename "$m" .load)"; done
a2enmod php8.6 headers

# 2. PHP 8.6 Runtime Hardening
PHP_INI="/etc/php/8.6/apache2/php.ini"
sed -i 's/^;\?upload_max_filesize = .*/upload_max_filesize = 32M/; s/^;\?post_max_size = .*/post_max_size = 32M/; s/^;\?memory_limit = .*/memory_limit = 256M/' "$PHP_INI"
sed -i 's/^;\?expose_php = .*/expose_php = Off/; s/^;\?allow_url_include = .*/allow_url_include = Off/' "$PHP_INI"
sed -i 's/^;\?disable_functions =.*/disable_functions = exec,passthru,shell_exec,system,proc_open,popen,parse_ini_file,show_source/' "$PHP_INI"

# 3. Apache2 Security Headers & Server Masking
cat > /etc/apache2/conf-available/security-hardening.conf <<'APACHE'
ServerTokens Prod
ServerSignature Off
TraceEnable Off
Header always set X-Content-Type-Options "nosniff"
Header always set X-Frame-Options "SAMEORIGIN"
Header always set Referrer-Policy "strict-origin-when-cross-origin"
APACHE
a2enconf security-hardening >/dev/null

# 4. UFW Firewall Hardening
[ ! -f /proc/net/if_inet6 ] && sed -i 's/^IPV6=.*/IPV6=no/' /etc/default/ufw
ufw default deny incoming
ufw default allow outgoing
ufw allow "${SSH_PORT}/tcp"
ufw allow 80/tcp
ufw allow 443/tcp
ufw allow from "$MGMT_NETWORK" to any port "$WEBMIN_PORT" proto tcp
ufw --force enable

# 5. Fail2ban Intrusion Prevention (SSH & Apache Auth)
BACKEND="auto"; [ ! -f /var/log/auth.log ] && BACKEND="systemd"
cat > /etc/fail2ban/jail.local <<F2B
[DEFAULT]
bantime = 1h
findtime = 10m
maxretry = 5

[sshd]
enabled = true
port = ${SSH_PORT}
backend = ${BACKEND}
maxretry = 3
bantime = 2h

[apache-auth]
enabled = true
port = http,https
logpath = /var/log/apache2/*error.log
maxretry = 5
F2B
systemctl enable --now fail2ban && systemctl restart fail2ban

# 6. SSH Daemon & Webmin Hardening
mkdir -p /etc/ssh/sshd_config.d
grep -q '^Include /etc/ssh/sshd_config.d/\*\.conf' /etc/ssh/sshd_config || sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
sed -i 's/^#*PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config
cat > /etc/ssh/sshd_config.d/99-hardening.conf <<SSH
Port ${SSH_PORT}
PermitRootLogin no
PermitEmptyPasswords no
MaxAuthTries 3
LoginGraceTime 30
X11Forwarding no
AllowAgentForwarding no
ClientAliveInterval 300
ClientAliveCountMax 2
AllowUsers ${NEW_USER}
SSH

if [ -f /etc/webmin/miniserv.conf ] && grep -q '^allow=' /etc/webmin/miniserv.conf; then
  for cidr in $WEBMIN_ALLOW_CIDR; do
    grep -Fq "$cidr" /etc/webmin/miniserv.conf || sed -i "s|^allow=\(.*\)|allow=\1 ${cidr}|" /etc/webmin/miniserv.conf
  done
fi

# 7. Kernel Sysctl Hardening & Automated Security Patches
cat > /etc/sysctl.d/99-lxc-hardening.conf <<SYSCTL
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.icmp_echo_ignore_broadcasts = 1
SYSCTL
sysctl --system >/dev/null 2>&1 || true

sshd -t && systemctl restart ssh apache2 mariadb webmin
systemctl enable --now unattended-upgrades 2>/dev/null || true

apt-get autoremove -y && apt-get clean
rm -f /var/webmin/modules/system-status/* /var/webmin/modules/package-updates/* 2>/dev/null || true
find /etc/webmin /usr/share/webmin -name 'collectinfo.pl' -exec perl {} \; 2>/dev/null || true

cat <<META > /tmp/meta.env
META_OS="$(grep PRETTY_NAME /etc/os-release | cut -d'"' -f2 | sed 's/Debian GNU\/Linux /debian /')"
META_APACHE="$(apache2 -v | head -n1 | sed -E 's|.*Apache/([0-9.]+).*|\1|')"
META_WEBMIN="$(cat /etc/webmin/version 2>/dev/null || dpkg-query -W -f='${Version}' webmin 2>/dev/null)"
META_PHP="$(php -v | head -n1 | awk '{print $2}')"
META_MDB="$(mariadb -NBe 'SELECT VERSION();' | cut -d- -f1)"
META
EOF
then
  eval "$(pct exec "$CTID" -- cat /tmp/meta.env)"
  pct exec "$CTID" -- rm -f /tmp/meta.env
  PHP_MM=$(echo "$META_PHP" | cut -d. -f1,2)
  MDB_MM=$(echo "$META_MDB" | cut -d. -f1,2)

  pct set "$CTID" -description "* ip address : ${IP_ONLY}
- domain : ${CT_DOMAIN}
- OS : ${META_OS}
- webserver : apache2 (${META_APACHE})
- control panel : webmin (${META_WEBMIN})
- repository php : custom repo php sury ${PHP_MM} (migrated from 8.4, active ${META_PHP} CLI & Apache)
- repository db : custom repo mariadb ${MDB_MM} (active ${META_MDB})

### Changelog
- **$(date +%F):** Initial provisioning (\`${IP_ONLY}\`, domain \`${CT_DOMAIN}\`, admin \`${NEW_USER}\`), full system upgrade, PHP CLI & Apache2 migration to ${META_PHP}, and layered hardening (UFW, Fail2ban SSH & Apache, SSH AllowUsers & Root Blocked, PHP/Apache security headers, unattended-upgrades)."

  pct reboot "$CTID"
  sleep 3
  for _ in $(seq 1 30); do pct exec "$CTID" -- systemctl is-active --quiet webmin 2>/dev/null && break; sleep 1; done
  pct exec "$CTID" -- bash -c "echo 'IP & Mask  : '\$(ip -4 -o addr show eth0 | awk '{print \$4}') && echo 'Sudo User  : '\$(getent group sudo | cut -d: -f4) && echo 'UFW        : '\$(ufw status | head -n1) && echo 'Fail2ban   : '\$(systemctl is-active fail2ban) && echo 'Webmin     : '\$(systemctl is-active webmin) && echo 'HTTP Local : '\$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: ${CT_DOMAIN}' http://127.0.0.1)"
else
  echo "[FAILED] Check error output above."
fi