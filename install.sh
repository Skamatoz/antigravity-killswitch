#!/bin/bash
# AGSwitch installer for macOS.
# Copies scripts to ~/agswitch, installs 3 LaunchDaemons (daily table update,
# enable rules at boot in no-rollback mode, 5-min refresh against current
# interfaces), adds shell aliases, updates the IP table and enables the kill
# switch with self-test. Idempotent: safe to re-run (also acts as updater).
#
# Usage: sudo ./install.sh [--no-start]
set -uo pipefail

LABEL_UPDATE="com.agswitch.update"
LABEL_BOOT="com.agswitch.boot"
LABEL_REFRESH="com.agswitch.refresh"
REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
NO_START=0
[ "${1:-}" = "--no-start" ] && NO_START=1

# --- resolve the real user (sudo resets $HOME) ---
if [ "$(id -u)" -ne 0 ] || [ -z "${SUDO_USER:-}" ] || [ "$SUDO_USER" = "root" ]; then
  echo "Run with sudo as a regular admin user:  sudo ./install.sh"
  exit 1
fi
REAL_USER="$SUDO_USER"
REAL_HOME="$(dscl . -read "/Users/$REAL_USER" NFSHomeDirectory | awk '{print $2}')"
INSTALL_DIR="$REAL_HOME/agswitch"
RC_FILE="$REAL_HOME/.zshrc"   # macOS default shell is zsh

echo "== AGSwitch installer (macOS) =="
echo "install dir : $INSTALL_DIR"
echo "user        : $REAL_USER"

# --- dependency check ---
MISSING=""
for dep in /usr/bin/python3 /usr/bin/curl /sbin/pfctl /sbin/ifconfig /usr/sbin/tcpdump; do
  [ -x "$dep" ] || MISSING="$MISSING $dep"
done
if [ -n "$MISSING" ]; then
  echo "!!! missing tools:$MISSING"
  echo "    python3 обычно ставится с Command Line Tools:  xcode-select --install"
  exit 1
fi

# --- copy scripts ---
mkdir -p "$INSTALL_DIR"
cp "$REPO_DIR/macos/agswitch.sh" "$REPO_DIR/macos/agupdate.sh" "$REPO_DIR/macos/aglog.sh" "$INSTALL_DIR/"
cp "$REPO_DIR/data/google_table.txt" "$INSTALL_DIR/" 2>/dev/null || true
chown -R "$REAL_USER" "$INSTALL_DIR"
chmod +x "$INSTALL_DIR"/*.sh

# --- generate LaunchDaemons (paths are machine-specific, so generated here) ---
GEN_DIR="$(mktemp -d)"
cat > "$GEN_DIR/$LABEL_UPDATE.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL_UPDATE</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$INSTALL_DIR/agswitch.sh</string>
        <string>update</string>
    </array>
    <key>StartCalendarInterval</key>
    <dict>
        <key>Hour</key>
        <integer>7</integer>
        <key>Minute</key>
        <integer>5</integer>
    </dict>
    <key>StandardOutPath</key>
    <string>$INSTALL_DIR/agupdate.log</string>
    <key>StandardErrorPath</key>
    <string>$INSTALL_DIR/agupdate.log</string>
</dict>
</plist>
EOF
cat > "$GEN_DIR/$LABEL_BOOT.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL_BOOT</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$INSTALL_DIR/agswitch.sh</string>
        <string>on</string>
        <string>keep</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <false/>
    <key>StandardOutPath</key>
    <string>$INSTALL_DIR/agwatch.log</string>
    <key>StandardErrorPath</key>
    <string>$INSTALL_DIR/agwatch.log</string>
</dict>
</plist>
EOF

cat > "$GEN_DIR/$LABEL_REFRESH.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL_REFRESH</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$INSTALL_DIR/agswitch.sh</string>
        <string>refresh</string>
    </array>
    <key>StartInterval</key>
    <integer>300</integer>
    <key>StandardOutPath</key>
    <string>$INSTALL_DIR/agrefresh.log</string>
    <key>StandardErrorPath</key>
    <string>$INSTALL_DIR/agrefresh.log</string>
</dict>
</plist>
EOF

load_daemon() {
  local plist="$1" label="$2"
  local dst="/Library/LaunchDaemons/$label.plist"
  # persist the plist BEFORE bootstrapping: launchd re-reads /Library/LaunchDaemons
  # at every boot, so a daemon bootstrapped from a temp file dies on reboot
  cp "$plist" "$dst"
  chown root:wheel "$dst"
  chmod 644 "$dst"
  launchctl bootout "system/$label" 2>/dev/null || true
  if ! launchctl bootstrap system "$dst" 2>/dev/null; then
    launchctl load -w "$dst"
  fi
}
load_daemon "$GEN_DIR/$LABEL_UPDATE.plist" "$LABEL_UPDATE"
load_daemon "$GEN_DIR/$LABEL_BOOT.plist" "$LABEL_BOOT"
load_daemon "$GEN_DIR/$LABEL_REFRESH.plist" "$LABEL_REFRESH"
rm -rf "$GEN_DIR"
echo "[ok] LaunchDaemons installed: $LABEL_UPDATE (daily 07:05), $LABEL_BOOT (at boot, keep), $LABEL_REFRESH (every 5 min)"

# --- shell aliases (idempotent marker block) ---
if [ -f "$RC_FILE" ] && grep -q "^# >>> agswitch >>>" "$RC_FILE"; then
  sed -i '' '/^# >>> agswitch >>>/,/^# <<< agswitch <<</d' "$RC_FILE"
fi
{
  echo "# >>> agswitch >>> (added by antigravity-killswitch install.sh)"
  echo "alias agson='sudo $INSTALL_DIR/agswitch.sh on'"
  echo "alias agsoff='sudo $INSTALL_DIR/agswitch.sh off'"
  echo "alias ags='sudo $INSTALL_DIR/agswitch.sh status'"
  echo "alias aglog='sudo $INSTALL_DIR/aglog.sh'"
  echo "# <<< agswitch <<<"
} >> "$RC_FILE"
chown "$REAL_USER" "$RC_FILE" 2>/dev/null || true
echo "[ok] aliases added to $RC_FILE (agson / agsoff / ags / aglog)"

# --- refresh the IP table as the real user (needs python3+network) ---
echo "== refreshing Google IP table =="
if sudo -u "$REAL_USER" "$INSTALL_DIR/agupdate.sh"; then
  :
else
  echo "[warn] table refresh failed — using bundled snapshot from data/"
fi

# --- enable the kill switch ---
if [ "$NO_START" -eq 0 ]; then
  echo "== enabling kill switch =="
  "$INSTALL_DIR/agswitch.sh" on || true
else
  echo "[skip] --no-start: not enabling. Enable later with:  sudo $INSTALL_DIR/agswitch.sh on"
fi

echo
echo "== done =="
echo "commands: agson / agsoff / ags / aglog   (new terminal or: source $RC_FILE)"
echo "status  : ags"
