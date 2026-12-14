#!/bin/bash
# AGSwitch — google-only kill switch v3 for macOS (pf).
# Blocks DIRECT egress to Google-owned IP ranges ONLY. Everything else is
# untouched: your VPN client routing keeps doing local-direct / foreign-via-tunnel.
#   Tunnel up   -> Google goes through the tunnel (allowed, encrypted to server).
#   Tunnel down -> direct packets to Google IPs are dropped. Google can never
#                  see your real IP. Messengers/banks/local sites unaffected.
# Usage: sudo agswitch.sh on|off|status|update
# Env overrides: AGS_GOOGLE_URL (default https://www.google.com),
#                AGS_CHECK_URL  (default https://ya.ru)
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
G_TABLE="$DIR/google_table.txt"
ANCHOR_FILE="/etc/pf.anchors/agswitch"
PFCTL="/sbin/pfctl"
MODE="${1:-status}"
GOOGLE_URL="${AGS_GOOGLE_URL:-https://www.google.com}"
CHECK_URL="${AGS_CHECK_URL:-https://ya.ru}"

build_anchor() {
  local utuns; utuns=$(ifconfig -l | tr ' ' '\n' | grep '^utun' | tr '\n' ' ')
  {
    echo "# generated $(date '+%F %T') by agswitch v3 (google-only)"
    echo "table <gip> persist file \"$G_TABLE\""
    echo "block drop out log to <gip>"
    echo "pass out quick on { $utuns } keep state"
  } > "$ANCHOR_FILE"
  chmod 600 "$ANCHOR_FILE"
}

selftest() {
  sleep 1
  local g_ok=0; local other_ok=0
  local LOGF=/tmp/agswitch-selftest.log
  : > "$LOGF"
  /usr/bin/curl -m 8 -sS -o /dev/null "$GOOGLE_URL" > "$LOGF.curl_g" 2>&1 && g_ok=1
  /usr/bin/curl -m 6 -sS -o /dev/null "$CHECK_URL" > "$LOGF.curl_other" 2>&1 && other_ok=1
  echo "selftest: google $([ $g_ok -eq 1 ] && echo OK || echo FAIL), non-google $([ $other_ok -eq 1 ] && echo OK || echo FAIL)"
  echo "details: $LOGF*"
  if [ $g_ok -eq 0 ] && [ $other_ok -eq 0 ]; then
    echo "!!! BOTH FAIL — rolling back kill switch (internet restored)"
    $PFCTL -d 2>/dev/null || true
    return 1
  fi
  return 0
}

load_rules() {
  echo 'anchor "agswitch" all' > /etc/pf.agmain
  echo "load anchor \"agswitch\" from \"$ANCHOR_FILE\"" >> /etc/pf.agmain
  if ! $PFCTL -f /etc/pf.agmain 2>/tmp/agswitch.err; then
    echo "!!! pf rejected the ruleset:"; cat /tmp/agswitch.err; rm -f /etc/pf.agmain; exit 1
  fi
  rm -f /etc/pf.agmain
  $PFCTL -e 2>/dev/null || true
}

case "$MODE" in
  on)
    [ "$(id -u)" -eq 0 ] || { echo "run with sudo"; exit 1; }
    [ -s "$G_TABLE" ] || { echo "empty google_table.txt — run first: sudo $0 update"; exit 1; }
    build_anchor
    load_rules
    echo "KILL SWITCH ON: direct-to-Google blocked, everything else untouched"
    selftest
    ;;
  off)
    [ "$(id -u)" -eq 0 ] || { echo "run with sudo"; exit 1; }
    $PFCTL -d 2>/dev/null || true
    echo "KILL SWITCH OFF"
    ;;
  status)
    if $PFCTL -s info 2>/dev/null | grep -q "Status: Enabled"; then
      if $PFCTL -s Anchors 2>/dev/null | grep -q agswitch; then
        echo "ON (google-only kill switch active)"
      else
        echo "pf enabled but agswitch anchor NOT loaded"
      fi
    else
      echo "OFF (pf disabled)"
    fi
    ;;
  update)
    # refresh Google table, then reload pf rules if pf is enabled
    "$DIR/agupdate.sh"
    if $PFCTL -s info 2>/dev/null | grep -q "Status: Enabled"; then
      build_anchor
      load_rules
      echo "pf rules reloaded with fresh table"
    else
      echo "pf is OFF — table updated, rules will pick it up on next 'agson'"
    fi
    ;;
  *) echo "usage: agswitch.sh on|off|status|update"; exit 1;;
esac
