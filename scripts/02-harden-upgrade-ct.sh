cat << 'SELESAI' > /tmp/run.sh
# ==========================================
# SKRIP 2: UPGRADE PHP 8.6 & HARDENING (EDIT CTID SAJA)
# ==========================================
CTID="7017"

# --- JANGAN UBAH DI BAWAH INI ---
CT_HOSTNAME=$(pct config "$CTID" | awk -F': ' '/^hostname:/{print $2}')
IP_ONLY=$(pct config "$CTID" | awk -F'ip=' '/^net0:/{split($2,a,"/"); print a[1]}')
CT_DOMAIN="${CT_HOSTNAME}.itk.ac.id"
NEW_USER="vps-${CT_HOSTNAME}"

if pct exec "$CTID" -- env DEBIAN_FRONTEND=noninteractive PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin bash -s << 'EOF'
set -e
systemctl stop apt-daily.service apt-daily-upgrade.service unattended-upgrades 2>/dev/null || true
while pgrep -x 'dpkg|apt|apt-get|unattended-upgr' >/dev/null; do sleep 2; done

dpkg --configure -a --force-confdef --force-confold
apt-get update
apt-get full-upgrade -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold"

PHP86_EXT=$(dpkg -l 'php8.4-*' 2>/dev/null | awk '/^ii/{print $2}' | sed 's/^php8\.4-/php8.6-/' | xargs -r apt-cache show --no-all-versions 2>/dev/null | awk '/^Package:/{print $2}' | tr '\n' ' ')
apt-get install -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" libapache2-mod-php8.6 php8.6-cli ${PHP86_EXT} ufw fail2ban
update-alternatives --set php /usr/bin/php8.6
for m in /etc/apache2/mods-enabled/php*.load; do [ -e "$m" ] && a2dismod "$(basename "$m" .load)"; done
a2enmod php8.6
sed -i 's/^upload_max_filesize = .*/upload_max_filesize = 32M/; s/^post_max_size = .*/post_max_size = 32M/; s/^memory_limit = .*/memory_limit = 256M/' /etc/php/8.6/apache2/php.ini

[ ! -f /proc/net/if_inet6 ] && sed -i 's/^IPV6=.*/IPV6=no/' /etc/default/ufw
ufw allow 55551/tcp && ufw allow 80/tcp && ufw allow 443/tcp
ufw allow from 10.0.0.0/8 to any port 55545 proto tcp
ufw --force enable

BACKEND="auto"; [ ! -f /var/log/auth.log ] && BACKEND="systemd"
printf "[sshd]\nenabled = true\nport = 55551\nbackend = %s\nmaxretry = 5\nbantime = 1h\n" "$BACKEND" > /etc/fail2ban/jail.local
systemctl enable --now fail2ban && systemctl restart fail2ban

sed -i 's/^#*PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config
if [ -f /etc/webmin/miniserv.conf ] && grep -q '^allow=' /etc/webmin/miniserv.conf; then
  grep -q '10\.31\.252\.0/24' /etc/webmin/miniserv.conf || sed -i 's|^allow=\(.*\)|allow=\1 10.31.252.0/24|' /etc/webmin/miniserv.conf
fi
sshd -t && systemctl restart ssh apache2 mariadb webmin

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
- repository php : custom repo php sury ${PHP_MM} (migrasi dari 8.4, terpasang ${META_PHP} CLI & Apache)
- repository db : custom repo mariadb ${MDB_MM} (terpasang ${META_MDB})

### Changelog
- **$(date +%F):** Provisioning awal (\`${IP_ONLY}/22\`, domain \`${CT_DOMAIN}\`, akun \`${NEW_USER}\`), update penuh paket sistem (\`apt full-upgrade\`), peralihan PHP CLI & modul Apache2 dari 8.4 ke ${META_PHP}, serta aktivasi UFW, Fail2ban (SSH port 55551), dan hardening SSH (Root Diblokir, Password User Aktif)."

  pct reboot "$CTID"
  sleep 3
  for i in $(seq 1 30); do pct exec "$CTID" -- systemctl is-active --quiet webmin 2>/dev/null && break; sleep 1; done
  pct exec "$CTID" -- bash -c "echo 'IP & Mask  : '\$(ip -4 -o addr show eth0 | awk '{print \$4}') && echo 'Akun Sudo  : '\$(getent group sudo | cut -d: -f4) && echo 'UFW        : '\$(ufw status | head -n1) && echo 'Fail2ban   : '\$(systemctl is-active fail2ban) && echo 'Webmin     : '\$(systemctl is-active webmin) && echo 'HTTP Lokal : '\$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: ${CT_DOMAIN}' http://127.0.0.1)"
else
  echo "[GAGAL] Cek baris error di atas."
fi
SELESAI
bash /tmp/run.sh; rm -f /tmp/run.sh