#!/usr/bin/env bash
cat << 'EOF' > /tmp/check-webmin.sh
#!/usr/bin/env bash
# Fleet-wide Webmin Service & Endpoint Health Check for Proxmox LXC
set -uo pipefail

[[ $EUID -eq 0 ]] || { echo "[ERROR] Run this script as root on the Proxmox VE host."; exit 1; }

printf "%-6s %-18s %-16s %-7s %-14s %-22s\n" "CTID" "HOSTNAME" "IP_ADDRESS" "PORT" "SERVICE" "WEB_CHECK"
printf "%-6s %-18s %-16s %-7s %-14s %-22s\n" "----" "--------" "----------" "----" "-------" "---------"

mapfile -t CT_LIST < <(pct list | awk 'NR>1 {print $1}' | sort -n)

for ct in "${CT_LIST[@]}"; do
  status=$(pct status "$ct" | awk '{print $2}')
  cfg=$(pct config "$ct")
  name=$(echo "$cfg" | awk -F': ' '/^hostname:/{print $2}')
  ip=$(echo "$cfg" | awk -F'ip=' '/^net0:/{split($2,a,"[/,]"); print a[1]}')

  if [ "$status" != "running" ]; then
    printf "%-6s %-18s %-16s %-7s %-14s %-22s\n" "$ct" "${name:-N/A}" "${ip:--}" "-" "stopped" "SKIPPED"
    continue
  fi

  if [ -z "$ip" ] \vert{}\vert{} [ "$ip" = "dhcp" ]; then
    ip=$(pct exec "$ct" -- hostname -I 2>/dev/null | awk '{print $1}')
  fi

  if ! pct exec "$ct" -- test -f /etc/webmin/miniserv.conf 2>/dev/null; then
    printf "%-6s %-18s %-16s %-7s %-14s %-22s\n" "$ct" "${name:-N/A}" "${ip:--}" "-" "not-installed" "N/A"
    continue
  fi

  port=$(pct exec "$ct" -- awk -F'=' '/^port=/{print $2}' /etc/webmin/miniserv.conf 2>/dev/null | tr -d '\r')
  ssl=$(pct exec "$ct" -- awk -F'=' '/^ssl=/{print $2}' /etc/webmin/miniserv.conf 2>/dev/null | tr -d '\r')
  port="${port:-10000}"
  proto="https"
  [ "$ssl" = "0" ] && proto="http"

  svc=$(pct exec "$ct" -- systemctl is-active webmin 2>/dev/null | tr -d '\r' || echo "inactive")
  code=$(curl -k -s -o /dev/null -w "\%{http_code}" --connect-timeout 2 --max-time 4 "${proto}://${ip}:${port}/" 2>/dev/null || echo "000")

  case "$code" in
    200|302) web_status="ONLINE (HTTP $code)" ;;
    403)     web_status="ONLINE - IP Restricted" ;;
    000)     web_status="DOWN / TIMEOUT" ;;
    *)       web_status="CHECK (HTTP $code)" ;;
  esac

  printf "%-6s %-18s %-16s %-7s %-14s %-22s\n" "$ct" "${name:-N/A}" "${ip:--}" "$port" "$svc" "$web_status"
done
EOF
bash /tmp/check-webmin.sh && rm -f /tmp/check-webmin.sh
