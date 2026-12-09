#!/usr/bin/env bash
# Automated Proxmox LXC Provisioning with Resource & Boot Standardization
set -euo pipefail

TEMPLATE_ID=9000
START_CTID=7001
COUNT=5
BASE_IP="10.10.10"
START_HOST_OCTET=11
CIDR=22
GATEWAY="10.10.8.1"
BRIDGE="vmbr0"
STORAGE="local-lvm"
MEMORY_MB=1024
SWAP_MB=512
BOOT_DELAY=15

for ((i=0; i<COUNT; i++)); do
  CTID=$((START_CTID + i))
  HOST_OCTET=$((START_HOST_OCTET + i))
  HOSTNAME="app-node-$(printf "\%02d" $((i + 1)))"
  IP_ADDR="${BASE_IP}.${HOST_OCTET}/${CIDR}"
  ORDER=$((i + 1))

  echo "[INFO] Cloning CT ${CTID} (${HOSTNAME}) -> IP${IP_ADDR}..."
  pct clone "$TEMPLATE_ID" "$CTID" \
    --hostname "$HOSTNAME" \
    --storage "$STORAGE" \
    --full 1

  pct set "$CTID" \
    --memory "$MEMORY_MB" \
    --swap "$SWAP_MB" \
    --net0 "name=eth0,bridge=${BRIDGE},ip=${IP_ADDR},gw=${GATEWAY}" \
    --startup "order=${ORDER},up=${BOOT_DELAY}"

  pct start "$CTID"
done

echo "[DONE] Provisioned ${COUNT} LXC containers with staggered boot order."
