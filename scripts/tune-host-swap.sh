#!/usr/bin/env bash
# Proxmox Host Memory/Swap Tuning & Container Standardization
set -euo pipefail

echo "[1/3] Locking kernel vm.swappiness=1..."
sed -i '/^vm\.swappiness/d' /etc/sysctl.conf
cat << 'SYSCTL' > /etc/sysctl.d/99-proxmox-swap.conf
vm.swappiness=1
SYSCTL
sysctl --system | grep swappiness

echo "[2/3] Enforcing 512MB swap limit & staggered boot across LXC containers..."
ORDER=1
for ct in $(pct list | awk 'NR>1 {print $1}' | sort -n); do
  pct set "$ct" -swap 512 -startup "order=${ORDER},up=15"
  ORDER=$((ORDER + 1))
done

echo "[3/3] Current host memory & I/O pressure status:"
free -h
head -n 2 /proc/pressure/io
