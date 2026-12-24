#!/bin/bash
# Puts this Mac back to "never installed" for testing a fresh install:
#   - quits the app and its watcher
#   - removes the app from ~/Applications and /Applications
#   - removes the user config, last-code state, log and the saved Check Point password
#   - revokes the app's Accessibility and Automation (Apple Events) grants
# Not touched: the project folder, the installer in dist/, Chrome's
# "Allow JavaScript from Apple Events", and a Login Items entry (remove that
# by hand in System Settings > General > Login Items).
set -u
security delete-generic-password -s "VPN Auto Login - Check Point" >/dev/null 2>&1 && echo "removed the saved Check Point password"
ID="com.nshmilovitz.fortiautologin"
pkill -f "VPN Auto Login.app/Contents/MacOS/VPNAutoLogin" 2>/dev/null && echo "quit app"
pkill -f "^/bin/bash .*vpn-auto-login\.sh --watch$" 2>/dev/null && echo "stopped watcher"
sleep 1
for f in "$HOME/Applications/VPN Auto Login.app" "/Applications/VPN Auto Login.app" \
         "$HOME/Applications/VPNAutoLogin.app" "/Applications/VPNAutoLogin.app" \
         "$HOME/.vpn-auto-login.conf" "$HOME/.vpn-auto-login.last" \
         "$HOME/Library/Logs/vpn-auto-login.log" "$HOME/.vpn-auto-login.tab" \
         "/Applications/Forti Auto Login.app"; do
    [[ -e "$f" ]] || continue
    if rm -rf "$f" 2>/dev/null; then echo "removed $f"
    else echo "cannot remove $f (the installer made it root-owned): sudo rm -rf \"$f\""; fi
done
tccutil reset Accessibility "$ID" >/dev/null 2>&1 && echo "revoked Accessibility"
tccutil reset AppleEvents "$ID"   >/dev/null 2>&1 && echo "revoked Automation (System Events / Chrome)"
echo "done. Fresh-install test: double-click the .pkg in dist/ and follow the installer."
