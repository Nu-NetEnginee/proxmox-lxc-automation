cat << 'SELESAI' > /tmp/run.sh
# ==========================================
# SKRIP 1: PROVISIONING AWAL CT (EDIT BAGIAN INI)
# ==========================================
TEMPLATE_ID="7499"
CTID="7017"
CT_HOSTNAME="nama-aplikasi"
CT_IP="10.64.40.18/22"
CT_GW="10.64.40.1"
DB_NAME="siprodi_aplikasi"
ROOT_PASS='GANTI_PASSWORD_ROOT'
USER_PASS='GANTI_PASSWORD_USER'
DB_ROOT_PASS='GANTI_PASSWORD_DB_ROOT'
DB_USER_PASS='GANTI_PASSWORD_DB_USER'

# --- JANGAN UBAH DI BAWAH INI ---
CT_HOSTNAME="${CT_HOSTNAME,,}"
[[ "$CT_IP" != */* ]] && CT_IP="${CT_IP}/22"
IP_ONLY="${CT_IP%%/*}"
CT_DOMAIN="${CT_HOSTNAME}.itk.ac.id"
NEW_USER="vps-${CT_HOSTNAME}"

if pct status "$CTID" >/dev/null 2>&1; then
  echo "[BATAL] CTID $CTID sudah ada! Ganti CTID di Notepad lalu paste ulang."
else
  pct clone "$TEMPLATE_ID" "$CTID" --hostname "$CT_HOSTNAME" --full 1
  BASE_NET0=$(pct config "$CTID" | awk -F': ' '/^net0:/{print $2}' | tr ',' '\n' | grep -vE '^(ip|gw)=' | paste -sd,)
  pct set "$CTID" -hostname "$CT_HOSTNAME" -cores 1 -memory 2048 -swap 512 -net0 "${BASE_NET0},ip=${CT_IP},gw=${CT_GW}" -nameserver 10.64.24.1 -onboot 1
  pct start "$CTID"
  sleep 5

  pct exec "$CTID" -- env CT_HOSTNAME="$CT_HOSTNAME" IP_ONLY="$IP_ONLY" CT_DOMAIN="$CT_DOMAIN" NEW_USER="$NEW_USER" DB_NAME="$DB_NAME" ROOT_PASS="$ROOT_PASS" USER_PASS="$USER_PASS" DB_ROOT_PASS="$DB_ROOT_PASS" DB_USER_PASS="$DB_USER_PASS" bash -s << 'EOF'
set -e
systemctl stop apt-daily.service apt-daily-upgrade.service unattended-upgrades 2>/dev/null || true
hostnamectl set-hostname "$CT_HOSTNAME" 2>/dev/null || hostname "$CT_HOSTNAME"
echo "$CT_HOSTNAME" > /etc/hostname
timedatectl set-timezone Asia/Makassar 2>/dev/null || true
sed -i "/kapuas\.local/d; /10\.64\.12\.100/d; /\bdebian13\b/d; /\b${CT_HOSTNAME}\b/d" /etc/hosts
echo "${IP_ONLY} ${CT_DOMAIN} ${CT_HOSTNAME}" >> /etc/hosts

passwd -u root 2>/dev/null || true; usermod -s /bin/bash root; echo "root:${ROOT_PASS}" | chpasswd
if [ "$NEW_USER" != "vps-debian13" ] && id "vps-debian13" >/dev/null 2>&1 && ! id "$NEW_USER" >/dev/null 2>&1; then
  pkill -u vps-debian13 2>/dev/null || true
  usermod -l "$NEW_USER" -d "/home/$NEW_USER" -m vps-debian13
  groupmod -n "$NEW_USER" vps-debian13 2>/dev/null || true
elif ! id "$NEW_USER" >/dev/null 2>&1; then
  useradd -m -s /bin/bash "$NEW_USER"
fi
echo "${NEW_USER}:${USER_PASS}" | chpasswd
usermod -aG sudo,www-data "$NEW_USER"

[ -f /etc/webmin/miniserv.users ] && sed -i "s/^vps-debian13:[^:]*/${NEW_USER}:x/; s/^${NEW_USER}:[^:]*/${NEW_USER}:x/; s/^root:[^:]*/root:x/" /etc/webmin/miniserv.users
[ -f /etc/webmin/webmin.acl ] && sed -i "s/^vps-debian13:/${NEW_USER}:/" /etc/webmin/webmin.acl

systemctl enable --now mariadb
for i in $(seq 1 15); do mysqladmin ping --silent 2>/dev/null && break; sleep 1; done
bs='\'; q="'"
ESC_R="${DB_ROOT_PASS//$bs/$bs$bs}"; ESC_R="${ESC_R//$q/$q$q}"
ESC_U="${DB_USER_PASS//$bs/$bs$bs}"; ESC_U="${ESC_U//$q/$q$q}"
SQL="CREATE DATABASE IF NOT EXISTS \`${DB_NAME}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci; CREATE USER IF NOT EXISTS '${NEW_USER}'@'localhost' IDENTIFIED BY '${ESC_U}'; ALTER USER '${NEW_USER}'@'localhost' IDENTIFIED BY '${ESC_U}'; GRANT ALL PRIVILEGES ON \`${DB_NAME}\`.* TO '${NEW_USER}'@'localhost'; ALTER USER 'root'@'localhost' IDENTIFIED BY '${ESC_R}'; FLUSH PRIVILEGES;"
mariadb -e "$SQL" 2>/dev/null || mariadb -u root -p"${DB_ROOT_PASS}" -e "$SQL"

printf "[client]\nuser=root\npassword=%s\n" "$DB_ROOT_PASS" > /root/.my.cnf && chmod 600 /root/.my.cnf
if [ -f /etc/webmin/mysql/config ]; then
  grep -vE '^(login|pass)=' /etc/webmin/mysql/config > /etc/webmin/mysql/config.tmp
  printf "login=root\npass=%s\n" "$DB_ROOT_PASS" >> /etc/webmin/mysql/config.tmp
  mv /etc/webmin/mysql/config.tmp /etc/webmin/mysql/config && chmod 600 /etc/webmin/mysql/config
fi

WEBROOT="/var/www/${CT_DOMAIN}"
mkdir -p "$WEBROOT" && chown -R "${NEW_USER}:www-data" "$WEBROOT" && chmod 2775 "$WEBROOT"
printf "<VirtualHost *:80>\n    ServerName %s\n    ServerAlias www.%s\n    DocumentRoot %s\n    <Directory %s>\n        Options -Indexes +FollowSymLinks\n        AllowOverride All\n        Require all granted\n    </Directory>\n    ErrorLog \${APACHE_LOG_DIR}/%s-error.log\n    CustomLog \${APACHE_LOG_DIR}/%s-access.log combined\n</VirtualHost>\n" "$CT_DOMAIN" "$CT_DOMAIN" "$WEBROOT" "$WEBROOT" "$CT_DOMAIN" "$CT_DOMAIN" > "/etc/apache2/sites-available/${CT_DOMAIN}.conf"
a2enmod rewrite >/dev/null 2>&1 || true
a2dissite 000-default.conf >/dev/null 2>&1 || true
a2ensite "${CT_DOMAIN}.conf" >/dev/null
systemctl restart apache2 mariadb webmin 2>/dev/null || true
EOF

  echo "OK: CT $CTID ($CT_DOMAIN | User: $NEW_USER | DB: $DB_NAME | Root: /var/www/${CT_DOMAIN}) siap lanjut ke Skrip 2"
fi
SELESAI
bash /tmp/run.sh; rm -f /tmp/run.sh