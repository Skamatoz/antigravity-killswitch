#!/bin/bash
# AGSwitch — google-only kill switch v3.1 for macOS (pf).
# Blocks DIRECT egress to Google-owned IP ranges ONLY. Everything else is
# untouched: your VPN client routing keeps doing local-direct / foreign-via-tunnel.
#   Tunnel up   -> Google goes through the tunnel (allowed, encrypted to server).
#   Tunnel down -> direct packets to Google IPs are dropped. Google can never
#                  see your real IP. Messengers/banks/local sites unaffected.
# Usage: sudo agswitch.sh on [keep] | off | status | update | refresh
#   on keep — daemon mode (boot): selftest reports but NEVER disables pf.
#     Rationale: at early boot the network may not be up yet, a rollback there
#     would silently leave the kill switch off all day. Fail-closed instead.
# Env overrides: AGS_GOOGLE_URL (default https://www.google.com),
#                AGS_CHECK_URL (default https://ya.ru),
#                AGS_CHECK_FALLBACKS (space-separated neutral URLs for selftest)
# v3.1 changes:
#   - refresh mode: network-free anchor rebuild (5-min daemon self-heals utun
#     churn after reboot / Wi-Fi <-> Ethernet <-> VPN switch)
#   - table validation (>= 500 prefixes) before any rules reload
#   - main ruleset load preserves /etc/pf.conf (merge, not replace)
#   - multi-URL neutral selftest (one blocked neutral site no longer causes rollback)
#   - update reloads rules WITH selftest (report-only)
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
G_TABLE="$DIR/google_table.txt"
ANCHOR_FILE="/etc/pf.anchors/agswitch"
PFCTL="/sbin/pfctl"
MODE="${1:-status}"
GOOGLE_URL="${AGS_GOOGLE_URL:-https://www.google.com}"
CHECK_URL="${AGS_CHECK_URL:-https://ya.ru}"

validate_table() {
  [ -s "$G_TABLE" ] || return 1
  local n
  n=$(grep -cEv '^(#|$)' "$G_TABLE")
  [ "$n" -ge 500 ] || return 1
  return 0
}

build_anchor() {
  local utuns
  utuns=$(ifconfig -l | tr ' ' '\n' | grep '^utun' | tr '\n' ' ')
  {
    echo "# generated $(date '+%F %T') by agswitch v3.1 (google-only)"
    echo "table <gip> persist file \"$G_TABLE\""
    echo "block drop out log to <gip>"
    # no utuns at all -> block-only anchor (fail-closed)
    [ -n "$utuns" ] && echo "pass out quick on { $utuns } keep state"
  } > "$ANCHOR_FILE"
  chmod 600 "$ANCHOR_FILE"
}

selftest() { # $1 = keep -> never disable pf on total failure (daemon/update context)
  local keep="${1:-}"
  sleep 1
  local g_ok=0; local other_ok=0
  local LOGF=/tmp/agswitch-selftest.log
  : > "$LOGF"
  /usr/bin/curl -m 8 -sS -o /dev/null "$GOOGLE_URL" > "$LOGF.curl_g" 2>&1 && g_ok=1
  # neutral (non-Google) checks: first success counts; fallbacks make the
  # rollback decision resistant to a single blocked site (e.g. ya.ru outage)
  local checks=("$CHECK_URL")
  local extra="${AGS_CHECK_FALLBACKS:-https://1.1.1.1 https://mail.ru https://www.wildberries.ru}"
  local u
  # shellcheck disable=SC2086  # fallback list is intentionally space-separated
  for u in $extra; do checks+=("$u"); done
  for u in "${checks[@]}"; do
    if /usr/bin/curl -m 6 -sS -o /dev/null "$u" > "$LOGF.curl_other" 2>&1; then other_ok=1; break; fi
  done
  echo "selftest: google $([ $g_ok -eq 1 ] && echo OK || echo FAIL), non-google $([ $other_ok -eq 1 ] && echo OK || echo FAIL)"
  echo "details: $LOGF*"
  if [ $g_ok -eq 0 ] && [ $other_ok -eq 0 ]; then
    if [ "$keep" = "keep" ]; then
      echo "!!! BOTH FAIL — no-rollback mode: block kept (fail-closed)"
      return 1
    fi
    echo "!!! BOTH FAIL — rolling back kill switch (internet restored)"
    $PFCTL -d 2>/dev/null || true
    return 1
  fi
  return 0
}

load_rules() {
  # Preserve the existing main ruleset: base the load file on /etc/pf.conf and
  # append the agswitch anchor, so rules/anchors from pf.conf survive. If pf.conf
  # is unreadable or unparsable, fall back to the minimal ruleset (old behavior).
  local MAINF=/etc/pf.agmain
  local merged=0
  if [ -r /etc/pf.conf ] && $PFCTL -nf /etc/pf.conf >/dev/null 2>&1; then
    cp /etc/pf.conf "$MAINF"
    if ! grep -q 'anchor "agswitch"' "$MAINF"; then
      echo 'anchor "agswitch" all' >> "$MAINF"
      echo "load anchor \"agswitch\" from \"$ANCHOR_FILE\"" >> "$MAINF"
    fi
    if $PFCTL -nf "$MAINF" >/dev/null 2>&1; then merged=1; fi
  fi
  if [ "$merged" -eq 0 ]; then
    echo 'anchor "agswitch" all' > "$MAINF"
    echo "load anchor \"agswitch\" from \"$ANCHOR_FILE\"" >> "$MAINF"
  fi
  if ! $PFCTL -f "$MAINF" 2>/tmp/agswitch.err; then
    echo "!!! pf rejected the ruleset:"; cat /tmp/agswitch.err; rm -f "$MAINF"; exit 1
  fi
  rm -f "$MAINF"
  $PFCTL -e 2>/dev/null || true
}

fix_ownership() { # daemon runs as root; keep ~/agswitch owned by the real user
  [ "$(id -u)" -eq 0 ] || return 0
  local owner
  owner=$(stat -f '%u' "$DIR" 2>/dev/null)
  if [ -n "$owner" ]; then chown -R "$owner" "$DIR" 2>/dev/null || true; fi
}

case "$MODE" in
  on)
    [ "$(id -u)" -eq 0 ] || { echo "run with sudo"; exit 1; }
    validate_table || { echo "google_table.txt missing/invalid — run first: sudo $0 update"; exit 1; }
    build_anchor
    load_rules
    echo "KILL SWITCH ON: direct-to-Google blocked, everything else untouched"
    selftest "${2:-}"
    ;;
  off)
    [ "$(id -u)" -eq 0 ] || { echo "run with sudo"; exit 1; }
    $PFCTL -d 2>/dev/null || true
    echo "KILL SWITCH OFF"
    ;;
  status)
    pf_info=$($PFCTL -s info 2>/dev/null)
    pf_anchors=$($PFCTL -s Anchors 2>/dev/null)
    case "$pf_info" in
      *"Status: Enabled"*)
        case "$pf_anchors" in
          *agswitch*) echo "ON (google-only kill switch active)";;
          *) echo "pf enabled but agswitch anchor NOT loaded";;
        esac;;
      *) echo "OFF (pf disabled)";;
    esac
    ;;
  update)
    # refresh Google table, then reload pf rules if pf is enabled.
    # Selftest here is report-only: a daemon at 07:05 must never disable pf.
    "$DIR/agupdate.sh"
    fix_ownership
    pf_info=$($PFCTL -s info 2>/dev/null)
    case "$pf_info" in
      *"Status: Enabled"*)
        if validate_table; then
          build_anchor
          load_rules
          echo "pf rules reloaded with fresh table"
          selftest keep
        else
          echo "table invalid — old rules left untouched"
        fi;;
      *) echo "pf is OFF — table updated, rules will pick it up on next 'agson'";;
    esac
    ;;
  refresh)
    # network-free rebuild of the anchor against the CURRENT interfaces.
    # Fixes the post-reboot gap: boot-time rules lack the VPN tunnel's utun,
    # so Google-through-tunnel stays dead until this runs (or manual agson).
    [ "$(id -u)" -eq 0 ] || { echo "run with sudo"; exit 1; }
    pf_info=$($PFCTL -s info 2>/dev/null)
    case "$pf_info" in
      *"Status: Enabled"*) ;;
      *) exit 0;;
    esac
    validate_table || { echo "google_table.txt invalid — skip refresh"; exit 1; }
    build_anchor
    load_rules
    echo "rules rebuilt against current interfaces"
    ;;
  *) echo "usage: agswitch.sh on [keep] | off | status | update | refresh"; exit 1;;
esac
