#!/bin/bash
# AGSwitch uninstaller for macOS. Full teardown:
# pf off, anchors/plists removed, aliases removed, ~/agswitch removed.
# Usage: sudo ./uninstall.sh
set -uo pipefail

LABEL_UPDATE="com.agswitch.update"
LABEL_BOOT="com.agswitch.boot"
LABEL_REFRESH="com.agswitch.refresh"

if [ "$(id -u)" -ne 0 ] || [ -z "${SUDO_USER:-}" ] || [ "$SUDO_USER" = "root" ]; then
  echo "Run with sudo as a regular admin user:  sudo ./uninstall.sh"
  exit 1
fi
REAL_USER="$SUDO_USER"
REAL_HOME="$(dscl . -read "/Users/$REAL_USER" NFSHomeDirectory | awk '{print $2}')"
INSTALL_DIR="$REAL_HOME/agswitch"
RC_FILE="$REAL_HOME/.zshrc"

echo "== AGSwitch uninstaller (macOS) =="

# 1. pf off + remove anchor artifacts
/sbin/pfctl -d 2>/dev/null || true
rm -f /etc/pf.anchors/agswitch /etc/pf.agmain
echo "[ok] pf disabled, anchor files removed"

# 2. unload and remove LaunchDaemons
launchctl bootout "system/$LABEL_UPDATE" 2>/dev/null || true
launchctl bootout "system/$LABEL_BOOT" 2>/dev/null || true
launchctl bootout "system/$LABEL_REFRESH" 2>/dev/null || true
rm -f "/Library/LaunchDaemons/$LABEL_UPDATE.plist" "/Library/LaunchDaemons/$LABEL_BOOT.plist" \
      "/Library/LaunchDaemons/$LABEL_REFRESH.plist"
echo "[ok] LaunchDaemons unloaded and removed"

# 3. remove shell aliases
if [ -f "$RC_FILE" ] && grep -q "^# >>> agswitch >>>" "$RC_FILE"; then
  sed -i '' '/^# >>> agswitch >>>/,/^# <<< agswitch <<</d' "$RC_FILE"
  chown "$REAL_USER" "$RC_FILE" 2>/dev/null || true
  echo "[ok] aliases removed from $RC_FILE"
fi

# 4. remove install dir (scripts + logs)
rm -rf "$INSTALL_DIR"
echo "[ok] removed $INSTALL_DIR"

echo
echo "== done: kill switch fully removed =="
