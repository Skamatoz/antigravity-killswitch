#!/bin/bash
# AGSwitch live logging of all Google-related traffic + kill-switch events.
#  VPN UP:   watches the tunnel interface: DNS queries for google domains and
#            connections to their fake-IPs -> [GOOGLE-DNS] / [GOOGLE-CONN]
#  VPN DOWN: [SWALLOWED] = VPN client kill switch swallowing traffic at the dead
#            tunnel; [PF-BLOCK] = pf blocked a direct-to-google packet.
# Events -> screen + ~/agswitch/blocks.log (survives terminal/SSH death).
# Usage: sudo aglog.sh        (until Ctrl+C)
#        sudo aglog.sh 120    (auto-stop after ~120s)
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
LOG="$DIR/blocks.log"
SECS="${1:-0}"
TCPDUMP=/usr/sbin/tcpdump

if [ "$(id -u)" -ne 0 ]; then echo "run with sudo (alias aglog does it)"; exit 1; fi

if ! /sbin/ifconfig pflog0 >/dev/null 2>&1; then
  /sbin/ifconfig pflog0 create || { echo "ERROR: could not create pflog0"; exit 1; }
fi
/sbin/ifconfig pflog0 up

detect_tun_if() {
  netstat -rn | awk '$1=="default" && $4 ~ /^utun/ {print $4; exit}'
}
TUN_IF="$(detect_tun_if)"
[ -z "$TUN_IF" ] && TUN_IF="utun4"

: > "$LOG.tmp"
echo "watching: $TUN_IF (VPN traffic, google-annotated) + pflog0 (pf blocks)"
echo "log file: $LOG — Ctrl+C to stop"

tunnel_up() {
  /usr/bin/curl -m 2 -s -o /dev/null "https://www.gstatic.com/generate_204"
}

logline() { echo "$(date '+%F %T') [$1] $2" | tee -a "$LOG.tmp"; }

# --- VPN up: DNS + connections on the tunnel, google-attributed via awk ---
watch_up() {
  "$TCPDUMP" -nli "$TUN_IF" -c 400 'port 53 or dst net 240.0.0.0/8' 2>/dev/null | awk '
    BEGIN { gre="(google|youtube|ytimg|ggpht|gstatic|googleapis|googleusercontent|withgoogle|gvt[0-9]|doubleclick|recaptcha|blogger|blogspot|android|googlehosted|appspot)" }
    /A\?/ {
      # DNS query line: "... 61457+ A? google.com. (32)"
      if (match($0, /A\? [A-Za-z0-9._-]+/)) {
        qn=substr($0, RSTART+3, RLENGTH-3)
        lastqn=qn
        if (qn ~ gre) print "GOOGLE-DNS " qn
      }
    }
    / A 240\./ {
      # DNS answer line: "... A 240.0.1.45" -> bind fake ip to last queried name
      if (match($0, /A 240\.[0-9]+\.[0-9]+\.[0-9]+/)) {
        ip=substr($0, RSTART+2, RLENGTH-2)
        gsub(/\.$/,"",ip)
        if (lastqn != "") map[ip]=lastqn
      }
    }
    / > 240\./ {
      # connection attempt to a fake ip
      if (match($0, /240\.[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:/)) {
        raw=substr($0, RSTART, RLENGTH)
        sub(/\.[0-9]+:$/,"",raw); dst=raw
        key=$3; if (seen[key]++) next
        d="unknown"; if (map[dst]!="") d=map[dst]
        if (d ~ gre) print "GOOGLE-CONN " d " -> " dst
      }
    }
  ' | while read -r l; do
        case "$l" in
          GOOGLE-DNS*)  logline "GOOGLE-DNS"  "${l#GOOGLE-DNS }";;
          GOOGLE-CONN*) logline "GOOGLE-CONN" "${l#GOOGLE-CONN }";;
        esac
      done
}

# --- VPN down: client kill switch swallowing + pf backstop ---
watch_down() {
  "$TCPDUMP" -nli "$TUN_IF" -c 5 'tcp port 443 or tcp port 80 or udp port 53' 2>/dev/null |
    while read -r l; do logline "SWALLOWED" "$l"; done
  "$TCPDUMP" -nli pflog0 -c 5 2>/dev/null |
    while read -r l; do case "$l" in *block*) logline "PF-BLOCK" "$l";; esac; done
}

STATE=""
LASTSTATE=""
while true; do
  if [ "$SECS" != "0" ]; then
    [ "${SECONDS:-0}" -ge "$SECS" ] 2>/dev/null && break
  fi
  if tunnel_up; then STATE="up"; else STATE="down"; fi

  if [ "$STATE" = "up" ]; then
    if [ "$LASTSTATE" != "up" ]; then
      logline "STATE" "VPN UP — logging google-domain activity on $TUN_IF"
    fi
    watch_up
  else
    if [ "$LASTSTATE" != "down" ]; then
      logline "STATE" "VPN DOWN — client kill switch is swallowing traffic at $TUN_IF; pf is the backstop"
    fi
    watch_down
  fi
  LASTSTATE="$STATE"
done

touch "$LOG"
cat "$LOG.tmp" >> "$LOG" 2>/dev/null
echo "stopped; log: $LOG"
