#!/usr/bin/env bash
cat << 'EOF' > /tmp/01-provision-lxc.sh
#!/usr/bin/env bash
set -Eeuo pipefail

# ==============================================================================
# Script 01: Proxmox VE LXC Provisioning & Privilege Isolation
# ==============================================================================
TEMPLATE_ID="9000"
DNS_SERVER="1.1.1.1"
TIMEZONE="UTC"

# Per-container values are asked at runtime, so this file needs no editing
ask() {
  local v=""
  while [[ -z "$v" ]]; do read -rp "$2: " v || exit 1; done
  printf -v "$1" '%s' "$v"
}
ask CTID        "New CTID (e.g. 101)"
ask CT_HOSTNAME "Hostname (e.g. web-app-01)"
ask CT_IP       "IP/CIDR (e.g. 192.0.2.20/24)"
ask CT_GW       "Gateway (e.g. 192.0.2.1)"
ask BASE_DOMAIN "Domain (e.g. example.com)"

# Passwords: type your own, or press Enter to generate a random one
GENERATED=""
ask_pass() {
  local v=""
  read -rsp "Password for $2 (Enter = random): " v || exit 1; echo
  if [[ -z "$v" ]]; then v="$(openssl rand -hex 12)"; GENERATED+="  $2 : $v"$'\n'; fi
  printf -v "$1" '%s' "$v"
}
ask_pass ROOT_PASS    "CT root"
ask_pass USER_PASS    "CT admin"
ask_pass DB_ROOT_PASS "DB root"
ask_pass DB_USER_PASS "DB user"

# --- Internal Execution Logic (Do Not Edit Below) ---
CT_HOSTNAME="${CT_HOSTNAME,,}"
[[ "$CT_IP" != */* ]] && CT_IP="${CT_IP}/24"
IP_ONLY="${CT_IP%%/*}"
CT_DOMAIN="${CT_HOSTNAME}.${BASE_DOMAIN}"
NEW_USER="vps-${CT_HOSTNAME}"
SECRET_FILE=""

cleanup() {
  if [ -n "$SECRET_FILE" ]; then rm -f "$SECRET_FILE"; fi
}
trap cleanup EXIT

# 1. Preflight Validation & Concurrency Lock
[[ "$CTID" =~ ^[0-9]+$ ]] || { echo "[ABORT] CTID must be numeric."; exit 1; }
[[ "$TEMPLATE_ID" =~ ^[0-9]+$ ]] || { echo "[ABORT] TEMPLATE_ID must be numeric."; exit 1; }
[[ "$CT_HOSTNAME" =~ ^[a-z0-9]([a-z0-9-]{0,24}[a-z0-9])?$ ]] || { echo "[ABORT] Invalid hostname format."; exit 1; }

python3 - "$CT_IP" "$CT_GW" << 'PY'
import ipaddress, sys
try:
    iface = ipaddress.ip_interface(sys.argv[1])
    gw = ipaddress.ip_address(sys.argv[2])
    assert iface.version == 4 and gw.version == 4 and gw in iface.network
except Exception:
    print("[ABORT] Invalid IP/CIDR or Gateway is outside the target subnet.")
    sys.exit(1)
PY

TEMPLATE_CONF="/etc/pve/lxc/${TEMPLATE_ID}.conf"
[[ -f "$TEMPLATE_CONF" ]] || { echo "[ABORT] Template CTID $TEMPLATE_ID not found."; exit 1; }
if grep -q '^lock:' "$TEMPLATE_CONF"; then
  echo "[ABORT] Template CTID $TEMPLATE_ID is currently locked ($(grep '^lock:' "$TEMPLATE_CONF"))."
  exit 1
fi
if pct status "$CTID" >/dev/null 2>&1; then
  echo "[ABORT] CTID $CTID already exists. Choose an unused CTID."
  exit 1
fi

exec 9>"/run/lock/ct-provision-${CTID}.lock"
flock -n 9 || { echo "[ABORT] Provisioning for CT $CTID is already running in another session."; exit 1; }

# 2. Clone & Configure LXC Resources (Including Searchdomain Override)
pct clone "$TEMPLATE_ID" "$CTID" --hostname "$CT_HOSTNAME" --full 1
BASE_NET0=$(pct config "$CTID" | awk -F': ' '/^net0:/{print $2}' | tr ',' '\n' | grep -vE '^(ip|gw)=' | paste -sd,)
pct set "$CTID" \
  -hostname "$CT_HOSTNAME" \
  -searchdomain "$BASE_DOMAIN" \
  -cores 1 \
  -memory 2048 \
  -swap 512 \
  -net0 "${BASE_NET0},ip=${CT_IP},gw=${CT_GW}" \
  -nameserver "$DNS_SERVER" \
  -onboot 1

# 3. Transfer Secrets via Ephemeral File (chmod 600)
SECRET_FILE="$(mktemp)"
chmod 600 "$SECRET_FILE"
cat > "$SECRET_FILE" << SECRET_EOF
ROOT_PASS=$(printf '%q' "$ROOT_PASS")
USER_PASS=$(printf '%q' "$USER_PASS")
DB_ROOT_PASS=$(printf '%q' "$DB_ROOT_PASS")
DB_USER_PASS=$(printf '%q' "$DB_USER_PASS")
CT_HOSTNAME=$(printf '%q' "$CT_HOSTNAME")
IP_ONLY=$(printf '%q' "$IP_ONLY")
CT_DOMAIN=$(printf '%q' "$CT_DOMAIN")
NEW_USER=$(printf '%q' "$NEW_USER")
TIMEZONE=$(printf '%q' "$TIMEZONE")
SECRET_EOF

pct start "$CTID"
for _ in $(seq 1 20); do pct exec "$CTID" -- true 2>/dev/null && break; sleep 1; done
pct push "$CTID" "$SECRET_FILE" /run/ct-provision-secrets
pct exec "$CTID" -- chmod 600 /run/ct-provision-secrets
rm -f "$SECRET_FILE" && SECRET_FILE=""

# 4. Internal Container Configuration
pct exec "$CTID" -- bash -s << 'INNER_EOF'
set -Eeuo pipefail
TEMP_CNF=""
remote_cleanup() {
  rm -f /run/ct-provision-secrets
  if [ -n "$TEMP_CNF" ]; then rm -f "$TEMP_CNF"; fi
}
trap remote_cleanup EXIT

# shellcheck source=/dev/null
source /run/ct-provision-secrets

systemctl stop apt-daily.service apt-daily-upgrade.service unattended-upgrades 2>/dev/null || true
hostnamectl set-hostname "$CT_HOSTNAME" 2>/dev/null || hostname "$CT_HOSTNAME"
echo "$CT_HOSTNAME" > /etc/hostname
timedatectl set-timezone "$TIMEZONE" 2>/dev/null || true

# SSH host keys must be unique per CT (pct clone copies the template's keys)
if command -v ssh-keygen >/dev/null; then
  rm -f /etc/ssh/ssh_host_*
  ssh-keygen -A
  systemctl restart ssh 2>/dev/null || true
fi
sed -i "/\bdebian13\b/d; /\b${CT_HOSTNAME}\b/d" /etc/hosts
echo "${IP_ONLY} ${CT_DOMAIN} ${CT_HOSTNAME}" >> /etc/hosts

# OS User Setup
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

# Webmin ACL Alignment & Root Webmin Denial (Tier-1 Isolation)
if [ -f /etc/webmin/miniserv.users ]; then
  awk -F: -v old="vps-debian13" -v new="$NEW_USER" '
    BEGIN { OFS=":" }
    $1 == old { $1=new }
    { print }
  ' /etc/webmin/miniserv.users > /etc/webmin/miniserv.users.tmp
  install -o root -g root -m 600 /etc/webmin/miniserv.users.tmp /etc/webmin/miniserv.users
  rm -f /etc/webmin/miniserv.users.tmp
fi
[ -f /etc/webmin/webmin.acl ] && sed -i "s/^vps-debian13:/${NEW_USER}:/" /etc/webmin/webmin.acl
if [ -f /etc/webmin/miniserv.conf ]; then
  sed -i '/^denyusers=/d' /etc/webmin/miniserv.conf
  echo "denyusers=root" >> /etc/webmin/miniserv.conf
fi

# MariaDB Configuration via Hex-Encoded SQL
systemctl enable --now mariadb
for _ in $(seq 1 15); do mysqladmin ping --silent 2>/dev/null && break; sleep 1; done

if mariadb -u root -e "SELECT 1" >/dev/null 2>&1; then
  DB_CMD=(mariadb -u root)
else
  TEMP_CNF="$(mktemp)" && chmod 600 "$TEMP_CNF"
  printf "[client]\nuser=root\npassword=%s\n" "$DB_ROOT_PASS" > "$TEMP_CNF"
  DB_CMD=(mariadb --defaults-extra-file="$TEMP_CNF")
fi

DB_ROOT_HEX="$(printf '%s' "$DB_ROOT_PASS" | od -An -tx1 | tr -d ' \n')"
DB_USER_HEX="$(printf '%s' "$DB_USER_PASS" | od -An -tx1 | tr -d ' \n')"

"${DB_CMD[@]}" << SQL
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

# Apache2 VirtualHost Setup
WEBROOT="/var/www/html"
mkdir -p "$WEBROOT" && chown -R "${NEW_USER}:www-data" "$WEBROOT" && chmod 2775 "$WEBROOT"
printf "<VirtualHost *:80>\n    ServerName %s\n    ServerAlias www.%s\n    DocumentRoot %s\n    <Directory %s>\n        Options -Indexes +FollowSymLinks\n        AllowOverride All\n        Require all granted\n    </Directory>\n    ErrorLog \${APACHE_LOG_DIR}/%s-error.log\n    CustomLog \${APACHE_LOG_DIR}/%s-access.log combined\n</VirtualHost>\n" \
  "$CT_DOMAIN" "$CT_DOMAIN" "$WEBROOT" "$WEBROOT" "$CT_DOMAIN" "$CT_DOMAIN" > "/etc/apache2/sites-available/${CT_DOMAIN}.conf"

a2enmod rewrite >/dev/null 2>&1 || true
a2dissite 000-default.conf >/dev/null 2>&1 || true
a2ensite "${CT_DOMAIN}.conf" >/dev/null
systemctl restart apache2 mariadb webmin 2>/dev/null || true
INNER_EOF

echo ""
echo "[OK] CT $CTID ($CT_DOMAIN | Admin: $NEW_USER | Webroot: /var/www/html) is ready for Script 02."
if [ -n "$GENERATED" ]; then
  echo "Generated passwords (save them to a password manager, then run: clear):"
  printf '%s' "$GENERATED"
fi
EOF
bash /tmp/01-provision-lxc.sh; rc=$?; rm -f /tmp/01-provision-lxc.sh; (exit $rc)
