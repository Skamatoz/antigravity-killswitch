#!/bin/bash
# AGSwitch table updater: refresh Google IP table from multiple open sources:
#  1) gstatic goog.json   - Google's official full range list
#  2) gstatic cloud.json  - Google Cloud service ranges
#  3) SPF netblocks       - _netblocks{,2,3}.google.com TXT records (mail/infra)
#  4) RADB whois          - every prefix announced by Google ASNs
# Then merge, dedupe, write google_table.txt (v4 + v6).
# All paths are resolved at runtime from the script location — no hardcoded homes.

set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
TMP="$DIR/.update_tmp"
mkdir -p "$TMP"
: > "$TMP/all.txt"

collect_json() { # file -> prefixes to stdout
  python3 - "$1" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
for p in d.get('prefixes',[]):
    if 'ipv4Prefix' in p: print(p['ipv4Prefix'])
    if 'ipv6Prefix' in p: print(p['ipv6Prefix'])
PY
}

curl -sL --max-time 30 "https://www.gstatic.com/ipranges/goog.json" -o "$TMP/goog.json"
collect_json "$TMP/goog.json" >> "$TMP/all.txt"

curl -sL --max-time 30 "https://www.gstatic.com/ipranges/cloud.json" -o "$TMP/cloud.json"
collect_json "$TMP/cloud.json" >> "$TMP/all.txt"

# SPF netblocks (ip4:/ip6: entries inside TXT records)
for nb in _netblocks.google.com _netblocks2.google.com _netblocks3.google.com; do
  dig +short TXT "$nb" 2>/dev/null | tr ' ' '\n' | grep -E '^ip[46]:' | sed 's/^ip[46]://' >> "$TMP/all.txt"
done

# RADB whois: every prefix announced by Google ASNs
for asn in AS15169 AS36003 AS36384 AS36385 AS36492 AS396982 AS19527 AS43515 AS41264 AS41295; do
  printf -- "-i origin %s\n" "$asn" | nc -w 15 whois.radb.net 43 2>/dev/null \
    | awk '/^route:/ {print $2} /^route6:/ {print $2}' >> "$TMP/all.txt"
done

python3 - "$TMP/all.txt" "$DIR/google_table.txt" <<'PY'
import sys,ipaddress,os
src,out=sys.argv[1],sys.argv[2]
MIN_PREFIXES=500  # healthy table is ~1300; fewer means sources failed — keep the old table
v4=set();v6=set()
for line in open(src):
    line=line.strip()
    if not line: continue
    try:
        n=ipaddress.ip_network(line, strict=False)
        (v4 if n.version==4 else v6).add(n)
    except Exception:
        pass
nets=sorted(v4)+sorted(v6)
if len(nets) < MIN_PREFIXES:
    print('!!! collected only %d prefixes (< %d) — sources broken, KEEPING the existing table' % (len(nets), MIN_PREFIXES))
    sys.exit(1)
# atomic write: a crash mid-write must never leave a truncated table (fail-open)
tmp=out+'.tmp'
with open(tmp,'w') as f:
    for n in nets: f.write(str(n)+'\n')
os.replace(tmp,out)
print('google_table.txt:',len(v4),'v4 +',len(v6),'v6 =',len(nets),'prefixes')
PY

rc=$?
rm -rf "$TMP"
if [ "$rc" -ne 0 ]; then
  echo "!!! update failed — previous google_table.txt left in place (fail-closed)"
  exit "$rc"
fi
echo "Note: reload rules after update: agson (the daily daemon reloads automatically)"
