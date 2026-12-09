cat << 'SELESAI' > /tmp/run.sh
#!/usr/bin/env bash
set -Eeuo pipefail

# ==========================================
# SKRIP 1: PROVISIONING AWAL CT (EDIT BAGIAN INI)
# ==========================================
TEMPLATE_ID="7499"
CTID="7017"
CT_HOSTNAME="nama-aplikasi"
CT_IP="10.64.40.18/22"
CT_GW="10.64.40.1"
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
SECRET_FILE=""

cleanup() { [ -n "$SECRET_FILE" ] && rm -f "$SECRET_FILE"; }
trap cleanup EXIT

# 1. Validasi Awal (Preflight) & Kunci Proses Ganda
[[ "$CTID" =~ ^[0-9]+$ ]] || { echo "[BATAL] CTID harus angka."; exit 1; }
[[ "$TEMPLATE_ID" =~ ^[0-9]+$ ]] || { echo "[BATAL] TEMPLATE_ID harus angka."; exit 1; }
[[ "$CT_HOSTNAME" =~ ^[a-z0-9]([a-z0-9-]{0,24}[a-z0-9])?$ ]] || { echo "[BATAL] Format hostname tidak valid."; exit 1; }
for p in "$ROOT_PASS" "$USER_PASS" "$DB_ROOT_PASS" "$DB_USER_PASS"; do
  [[ -n "$p" && "$p" != GANTI_PASSWORD_* ]] || { echo "[BATAL] Isi semua 4 password dari Teampass terlebih dahulu."; exit 1; }
done

python3 - "$CT_IP" "$CT_GW" <<'PY'
import ipaddress, sys
try:
    iface = ipaddress.ip_interface(sys.argv[1])
    gw = ipaddress.ip_address(sys.argv[2])
    assert iface.version == 4 and gw.version == 4 and gw in iface.network
except Exception:
    print("[BATAL] Format CT_IP atau CT_GW tidak valid / beda subnet.")
    sys.exit(1)
PY

[[ -f "/etc/pve/lxc/${TEMPLATE_ID}.conf" ]] || { echo "[BATAL] Template $TEMPLATE_ID tidak ditemukan."; exit 1; }
if pct status "$CTID" >/dev/null 2>&1; then
  echo "[BATAL] CTID $CTID sudah ada! Ganti CTID di Notepad lalu paste ulang."
  exit 1
fi

exec 9>"/run/lock/ct-provision-${CTID}.lock"
flock -n 9 || { echo "[BATAL] Provisioning CT $CTID sedang berjalan di sesi lain."; exit 1; }

# 2. Clone & Konfigurasi Network
pct clone "$TEMPLATE_ID" "$CTID" --hostname "$CT_HOSTNAME" --full 1
BASE_NET0=$(pct config "$CTID" | awk -F': ' '/^net0:/{print $2}' | tr ',' '\n' | grep -vE '^(ip|gw)=' | paste -sd,)
pct set "$CTID" -hostname "$CT_HOSTNAME" -cores 1 -memory 2048 -swap 512 -net0 "${BASE_NET0},ip=${CT_IP},gw=${CT_GW}" -nameserver 10.64.24.1 -onboot 1

# 3. Kirim Kredensial via File Rahasia (chmod 600)
SECRET_FILE="$(mktemp)"
chmod 600 "$SECRET_FILE"
cat > "$SECRET_FILE" <<EOF
ROOT_PASS=$(printf '%q' "$ROOT_PASS")
USER_PASS=$(printf '%q' "$USER_PASS")
DB_ROOT_PASS=$(printf '%q' "$DB_ROOT_PASS")
DB_USER_PASS=$(printf '%q' "$DB_USER_PASS")
CT_HOSTNAME=$(printf '%q' "$CT_HOSTNAME")
IP_ONLY=$(printf '%q' "$IP_ONLY")
CT_DOMAIN=$(printf '%q' "$CT_DOMAIN")
NEW_USER=$(printf '%q' "$NEW_USER")
EOF

pct start "$CTID"
for i in $(seq 1 20); do pct exec "$CTID" -- true 2>/dev/null && break; sleep 1; done
pct push "$CTID" "$SECRET_FILE" /run/ct-provision-secrets
pct exec "$CTID" -- chmod 600 /run/ct-provision-secrets
rm -f "$SECRET_FILE" && SECRET_FILE=""

# 4. Konfigurasi Internal CT
pct exec "$CTID" -- bash -s << 'EOF'
set -Eeuo pipefail
TEMP_CNF=""
remote_cleanup() {
  rm -f /run/ct-provision-secrets
  [ -n "$TEMP_CNF" ] && rm -f "$TEMP_CNF"
}
trap remote_cleanup EXIT
source /run/ct-provision-secrets

systemctl stop apt-daily.service apt-daily-upgrade.service unattended-upgrades 2>/dev/null || true
hostnamectl set-hostname "$CT_HOSTNAME" 2>/dev/null || hostname "$CT_HOSTNAME"
echo "$CT_HOSTNAME" > /etc/hostname
timedatectl set-timezone Asia/Makassar 2>/dev/null || true
sed -i "/kapuas\.local/d; /10\.64\.12\.100/d; /\bdebian13\b/d; /\b${CT_HOSTNAME}\b/d" /etc/hosts
echo "${IP_ONLY} ${CT_DOMAIN} ${CT_HOSTNAME}" >> /etc/hosts

passwd -u root 2>/dev/null || true
usermod -s /bin/bash root
echo "root:${ROOT_PASS}" | chpasswd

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

if mariadb -u root -e "SELECT 1" >/dev/null 2>&1; then
  DB_CMD=(mariadb -u root)
else
  TEMP_CNF="$(mktemp)" && chmod 600 "$TEMP_CNF"
  printf "[client]\nuser=root\npassword=%s\n" "$DB_ROOT_PASS" > "$TEMP_CNF"
  DB_CMD=(mariadb --defaults-extra-file="$TEMP_CNF")
fi

DB_ROOT_HEX="$(printf '%s' "$DB_ROOT_PASS" | od -An -tx1 | tr -d ' \n')"
DB_USER_HEX="$(printf '%s' "$DB_USER_PASS" | od -An -tx1 | tr -d ' \n')"

"${DB_CMD[@]}" <<SQL
SET @s1 = CONCAT("CREATE USER IF NOT EXISTS '${NEW_USER}'@'localhost' IDENTIFIED BY ", QUOTE(CONVERT(0x${DB_USER_HEX} USING utf8mb4)));
PREPARE stmt FROM @s1; EXECUTE stmt; DEALLOCATE PREPARE stmt;
SET @s2 = CONCAT("ALTER USER '${NEW_USER}'@'localhost' IDENTIFIED BY ", QUOTE(CONVERT(0x${DB_USER_HEX} USING utf8mb4)));
PREPARE stmt FROM @s2; EXECUTE stmt; DEALLOCATE PREPARE stmt;
GRANT ALL PRIVILEGES ON *.* TO '${NEW_USER}'@'localhost' WITH GRANT OPTION;

SET @s3 = CONCAT("ALTER USER 'root'@'localhost' IDENTIFIED BY ", QUOTE(CONVERT(0x${DB_ROOT_HEX} USING utf8mb4)));
PREPARE stmt FROM @s3; EXECUTE stmt; DEALLOCATE PREPARE stmt;
FLUSH PRIVILEGES;
SQL

printf "[client]\nuser=root\npassword=%s\n" "$DB_ROOT_PASS" > /root/.my.cnf && chmod 600 /root/.my.cnf
if [ -f /etc/webmin/mysql/config ]; then
  grep -vE '^(login|pass)=' /etc/webmin/mysql/config > /etc/webmin/mysql/config.tmp
  printf "login=root\npass=%s\n" "$DB_ROOT_PASS" >> /etc/webmin/mysql/config.tmp
  mv /etc/webmin/mysql/config.tmp /etc/webmin/mysql/config && chmod 600 /etc/webmin/mysql/config
fi

WEBROOT="/var/www/html"
mkdir -p "$WEBROOT" && chown -R "${NEW_USER}:www-data" "$WEBROOT" && chmod 2775 "$WEBROOT"
printf "<VirtualHost *:80>\n    ServerName %s\n    ServerAlias www.%s\n    DocumentRoot %s\n    <Directory %s>\n        Options -Indexes +FollowSymLinks\n        AllowOverride All\n        Require all granted\n    </Directory>\n    ErrorLog \${APACHE_LOG_DIR}/%s-error.log\n    CustomLog \${APACHE_LOG_DIR}/%s-access.log combined\n</VirtualHost>\n" "$CT_DOMAIN" "$CT_DOMAIN" "$WEBROOT" "$WEBROOT" "$CT_DOMAIN" "$CT_DOMAIN" > "/etc/apache2/sites-available/${CT_DOMAIN}.conf"
a2enmod rewrite >/dev/null 2>&1 || true
a2dissite 000-default.conf >/dev/null 2>&1 || true
a2ensite "${CT_DOMAIN}.conf" >/dev/null
systemctl restart apache2 mariadb webmin 2>/dev/null || true
EOF

echo "OK: CT $CTID ($CT_DOMAIN | User: $NEW_USER | DB: Global Admin | Root: /var/www/html) siap lanjut ke Skrip 2"
SELESAI
bash /tmp/run.sh; rm -f /tmp/run.sh