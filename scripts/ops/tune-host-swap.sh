#!/usr/bin/env bash
# Proxmox Host Memory/Swap Tuning & Container Boot Standardization
set -Eeuo pipefail

TARGET_SWAPPINESS="1"
CT_SWAP_MB="512"
BOOT_DELAY_SEC="15"

[[ $EUID -eq 0 ]] || { echo "[ERROR] Run this script as root on the Proxmox VE host."; exit 1; }

echo "[1/3] Locking kernel vm.swappiness=${TARGET_SWAPPINESS}..."
sed -i '/^vm\.swappiness/d' /etc/sysctl.conf
cat << SYSCTL > /etc/sysctl.d/99-proxmox-swap.conf
vm.swappiness=${TARGET_SWAPPINESS}
SYSCTL
sysctl --system | grep swappiness

echo "[2/3] Enforcing ${CT_SWAP_MB}MB swap limit & staggered boot across LXC containers..."
mapfile -t CT_LIST < <(pct list | awk 'NR>1 {print $1}' | sort -n)

ORDER=1
for ct in "${CT_LIST[@]}"; do
  if pct config "$ct" | grep -q '^template: 1'; then
    echo "  - Skipping template CT ${ct}"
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