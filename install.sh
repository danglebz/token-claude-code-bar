#!/bin/bash
# Builds TokenBar, installs it to ~/Applications, wires the Claude Code
# statusLine shim, and registers a login agent. Idempotent; run it again after
# any code change. Reverse it with ./uninstall.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/Applications/TokenBar.app"
SHIM="$HOME/bin/tokenbar-statusline.sh"
SETTINGS="$HOME/.claude/settings.json"
AGENT="$HOME/Library/LaunchAgents/com.dabz.tokenbar.plist"

# Macs without a Touch Bar never launch TouchBarServer, so this is the cheapest
# honest check before installing something that has nowhere to draw.
if ! /usr/bin/pgrep -x TouchBarServer >/dev/null 2>&1; then
    echo "warning: TouchBarServer is not running — this Mac may not have a Touch Bar."
    echo "         Installing anyway, but TokenBar will have nowhere to draw."
    echo
fi

mkdir -p "$HOME/.claude"
[ -f "$SETTINGS" ] || echo '{}' > "$SETTINGS"

"$ROOT/build.sh"

echo "installing app…"
mkdir -p "$HOME/Applications"
launchctl bootout "gui/$UID/com.dabz.tokenbar" 2>/dev/null || true
pkill -x TokenBar 2>/dev/null || true
rm -rf "$DEST"
cp -R "$ROOT/build/TokenBar.app" "$DEST"

echo "installing statusline shim…"
mkdir -p "$HOME/bin"
# Chain to whatever statusline is configured today, unless that is already us.
PREV="$(/usr/bin/python3 - "$SETTINGS" <<'PY'
import json, sys
try:
    with open(sys.argv[1]) as fh:
        cmd = (json.load(fh).get("statusLine") or {}).get("command") or ""
except Exception:
    cmd = ""
print("" if "tokenbar-statusline" in cmd else cmd)
PY
)"
cp "$ROOT/hooks/tokenbar-statusline.sh" "$SHIM"
if [ -n "$PREV" ]; then
    /usr/bin/sed -i '' "s|^NEXT=.*|NEXT=\"${PREV}\"|" "$SHIM"
    echo "  chaining to existing statusline: $PREV"
fi
chmod +x "$SHIM"

echo "pointing Claude Code statusLine at the shim…"
/usr/bin/python3 - "$SETTINGS" "$SHIM" <<'PY'
import json, os, shutil, sys
path, shim = sys.argv[1], sys.argv[2]
try:
    with open(path) as fh:
        settings = json.load(fh)
except (ValueError, OSError):
    settings = {}
if (settings.get("statusLine") or {}).get("command") != shim:
    shutil.copy2(path, path + ".bak-tokenbar")
    line = settings.get("statusLine") or {"type": "command"}
    line["command"] = shim
    settings["statusLine"] = line
    tmp = path + ".tmp"
    with open(tmp, "w") as fh:
        json.dump(settings, fh, indent=2)
        fh.write("\n")
    os.replace(tmp, path)
    print("  updated (backup: %s.bak-tokenbar)" % os.path.basename(path))
else:
    print("  already wired")
PY

echo "registering login agent…"
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>            <string>com.dabz.tokenbar</string>
    <key>ProgramArguments</key> <array><string>$DEST/Contents/MacOS/TokenBar</string></array>
    <key>RunAtLoad</key>        <true/>
    <key>ProcessType</key>      <string>Interactive</string>
</dict>
</plist>
PLIST
launchctl bootstrap "gui/$UID" "$AGENT"

echo
echo "done — TokenBar now owns the Touch Bar."
echo "  · tap a usage pill to force a refresh"
echo "  · tap ›› to hand the bar back to the front app for 30s"
echo "  · pkill -x TokenBar to stop it"
echo
echo "The first refresh asks for keychain access to read Claude Code's OAuth"
echo "token — choose Always Allow. Rebuilding changes the ad-hoc signature, so"
echo "the prompt returns after each ./install.sh."
