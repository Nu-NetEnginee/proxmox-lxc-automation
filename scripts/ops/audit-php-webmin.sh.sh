#!/usr/bin/env bash
cat << 'EOF' > /tmp/audit-php-webmin.sh
#!/usr/bin/env bash
set -Eeuo pipefail

# ==============================================================================
# Ops Audit: Fleet-Wide PHP & Webmin Version Compliance Check
# Usage: ./audit-php-webmin.sh [--no-refresh]
# ==============================================================================
REFRESH_APT=1
[[ "${1:-}" == "--no-refresh" ]] && REFRESH_APT=0

WM_UPSTREAM=$(curl -fsSL --max-time 4 https://api.github.com/repos/webmin/webmin/releases/latest 2>/dev/null \
  | awk -F'"' '/"tag_name":/{print $4; exit}' | sed 's/^v//' || true)
[ -z "$WM_UPSTREAM" ] && WM_UPSTREAM="N/A"

echo "=========================================================================================================="
echo " LXC FLEET PHP & WEBMIN VERSION AUDIT (Webmin Upstream Latest: ${WM_UPSTREAM})"
echo "=========================================================================================================="
printf "%-6s %-16s %-11s %-11s %-22s %-10s %-10s %-20s\n" \
  "CTID" "HOSTNAME" "PHP VER" "PHP MODE" "PHP STATUS" "WEBMIN" "SERVICE" "WEBMIN STATUS"
echo "----------------------------------------------------------------------------------------------------------"

TOTAL=0
NEEDS_ACTION=0

while read -r ctid status name; do
  [ -z "$ctid" ] && continue
  TOTAL=$((TOTAL + 1))

  if [ "$status" != "running" ]; then
    printf "%-6s %-16s %-11s %-11s %-22s %-10s %-10s %-20s\n" \
      "$ctid" "$name" "-" "-" "SKIPPED ($status)" "-" "-" "-"
    continue
  fi

  RESULT=$(pct exec "$ctid" -- bash -s -- "$REFRESH_APT" "$WM_UPSTREAM" << 'INNER_EOF'
set -Eeuo pipefail
REFRESH="$1"
UPSTREAM="$2"

if [ "$REFRESH" -eq 1 ] && ! pgrep -x 'dpkg|apt|apt-get|unattended-upgr' >/dev/null 2>&1; then
  timeout 20 apt-get update -qq 2>/dev/null || true
fi

# 1. PHP Version & Runtime Audit
if command -v php >/dev/null 2>&1; then
  PHP_VER=$(php -r 'echo PHP_VERSION;' 2>/dev/null || echo "-")
  PHP_MM=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;' 2>/dev/null || echo "")

  if systemctl is-active --quiet "php${PHP_MM}-fpm" 2>/dev/null; then
    PHP_MODE="${PHP_MM}-FPM"
  elif apachectl -M 2>/dev/null | grep -q 'php_module'; then
    PHP_MODE="mod_php"
  else
    PHP_MODE="CLI-only"
  fi

  PHP_INST=$(dpkg-query -W -f='${Version}' "php${PHP_MM}-cli" 2>/dev/null || echo "")
  PHP_CAND=$(apt-cache policy "php${PHP_MM}-cli" 2>/dev/null | awk '/Candidate:/ {print $2; exit}')
  PHP86_CAND=$(apt-cache policy php8.6-cli 2>/dev/null | awk '/Candidate:/ {print $2; exit}')

  if [ "$PHP_MM" != "8.6" ]; then
    if [ -n "$PHP86_CAND" ] && [ "$PHP86_CAND" != "(none)" ]; then
      PHP_STAT="UPGRADE -> 8.6"
    else
      PHP_STAT="LEGACY (${PHP_MM})"
    fi
  elif [ -n "$PHP_CAND" ] && [ "$PHP_CAND" != "(none)" ] && [ "$PHP_INST" != "$PHP_CAND" ]; then
    PHP_STAT="PATCH AVAILABLE"
  elif [ "$PHP_MODE" = "mod_php" ]; then
    PHP_STAT="OK (MIGRATE FPM)"
  else
    PHP_STAT="UP-TO-DATE"
  fi
else
  PHP_VER="-"
  PHP_MODE="-"
  PHP_STAT="NOT INSTALLED"
fi

# 2. Webmin Version & Repository Audit
WM_INST=$(dpkg-query -W -f='${Version}' webmin 2>/dev/null || cat /etc/webmin/version 2>/dev/null || echo "-")
WM_SVC=$(systemctl is-active webmin 2>/dev/null || echo "inactive")

if [ "$WM_INST" = "-" ]; then
  WM_STAT="NOT INSTALLED"
else
  WM_CAND=$(apt-cache policy webmin 2>/dev/null | awk '/Candidate:/ {print $2; exit}')
  if [ -n "$WM_CAND" ] && [ "$WM_CAND" != "(none)" ] && [ "$WM_INST" != "$WM_CAND" ]; then
    WM_STAT="UPDATE -> ${WM_CAND}"
  elif [ "$UPSTREAM" != "N/A" ] && [[ "$WM_INST" != "${UPSTREAM}"* ]]; then
    WM_STAT="NEW UPSTREAM (${UPSTREAM})"
  else
    WM_STAT="UP-TO-DATE"
  fi
fi

printf '%s|%s|%s|%s|%s|%s\n' "$PHP_VER" "$PHP_MODE" "$PHP_STAT" "$WM_INST" "$WM_SVC" "$WM_STAT"
INNER_EOF
)

  IFS='|' read -r php_ver php_mode php_stat wm_ver wm_svc wm_stat <<< "$RESULT"
  if [[ "$php_stat" != "UP-TO-DATE" && "$php_stat" != "NOT INSTALLED" ]] || \
     [[ "$wm_stat" != "UP-TO-DATE" && "$wm_stat" != "NOT INSTALLED" ]]; then
    NEEDS_ACTION=$((NEEDS_ACTION + 1))
  fi

  printf "%-6s %-16s %-11s %-11s %-22s %-10s %-10s %-20s\n" \
    "$ctid" "$name" "$php_ver" "$php_mode" "$php_stat" "$wm_ver" "$wm_svc" "$wm_stat"
done < <(pct list | awk 'NR>1 {print $1, $2, $NF}')

echo "=========================================================================================================="
echo " Summary: ${TOTAL} Containers scanned | ${NEEDS_ACTION} Containers require update or FPM migration"
echo "=========================================================================================================="
EOF
bash /tmp/audit-php-webmin.sh "$@" && rm -f /tmp/audit-php-webmin.sh