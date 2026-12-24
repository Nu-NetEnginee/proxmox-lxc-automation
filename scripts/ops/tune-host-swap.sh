#!/usr/bin/env bash
cat << 'EOF' > /tmp/tune-host-swap.sh
#!/usr/bin/env bash
set -Eeuo pipefail

# ==============================================================================
# Proxmox Host Memory/Swap Tuning & Container Boot Standardization
# ==============================================================================
TARGET_SWAPPINESS="1"
CT_SWAP_MB="512"
BOOT_DELAY_SEC="15"
EXCLUDE_CTIDS=""

[[ $EUID -eq 0 ]] || { echo "[ERROR] Run this script as root on the Proxmox VE host."; exit 1; }

is_excluded() {
  local target="$1"
  for ex in $EXCLUDE_CTIDS; do
    [[ "$target" == "$ex" ]] && return 0
  done
  return 1
}

BACKUP_DIR="/root/lxc-conf-backup-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BACKUP_DIR"
cp -a /etc/pve/lxc/*.conf "$BACKUP_DIR/" 2>/dev/null || true
echo "[0/3] Backed up container configs to ${BACKUP_DIR}"

echo "[1/3] Locking kernel vm.swappiness=${TARGET_SWAPPINESS}..."
if [ -f /etc/sysctl.conf ]; then sed -i '/^vm\.swappiness/d' /etc/sysctl.conf; fi
cat << SYSCTL > /etc/sysctl.d/99-proxmox-swap.conf
vm.swappiness=${TARGET_SWAPPINESS}
SYSCTL
sysctl --system | grep swappiness

echo "[2/3] Enforcing ${CT_SWAP_MB}MB swap limit & staggered boot across LXC containers..."
mapfile -t CT_LIST < <(pct list | awk 'NR>1 {print $1}' | sort -n)

ORDER=1
for ct in "${CT_LIST[@]}"; do
  cfg=$(pct config "$ct" 2>/dev/null || true)
  if grep -qE '^(template: 1|lock:)' <<< "$cfg" || is_excluded "$ct"; then
    echo "  - Skipping CT ${ct} (template/locked/excluded)"
    continue
  fi
  pct set "$ct" -swap "$CT_SWAP_MB" -startup "order=${ORDER},up=${BOOT_DELAY_SEC}"
  ORDER=$((ORDER + 1))
done

echo "[3/3] Current host memory & I/O pressure status:"
free -h
if [ -r /proc/pressure/io ]; then
  head -n 2 /proc/pressure/io
fi
EOF
bash /tmp/tune-host-swap.sh && rm -f /tmp/tune-host-swap.sh
