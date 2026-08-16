#!/bin/bash
# Removes TokenBar and hands the Claude Code statusLine back to whatever the
# shim was chaining to.
set -euo pipefail

SHIM="$HOME/bin/tokenbar-statusline.sh"
SETTINGS="$HOME/.claude/settings.json"
AGENT="$HOME/Library/LaunchAgents/com.dabz.tokenbar.plist"

launchctl bootout "gui/$UID/com.dabz.tokenbar" 2>/dev/null || true
pkill -x TokenBar 2>/dev/null || true
rm -f "$AGENT"
rm -rf "$HOME/Applications/TokenBar.app"

if [ -f "$SHIM" ]; then
    PREV="$(/usr/bin/sed -n 's|^NEXT="\(.*\)".*|\1|p' "$SHIM" | head -1)"
    PREV="${PREV/#\$HOME/$HOME}"
    /usr/bin/python3 - "$SETTINGS" "$SHIM" "$PREV" <<'PY'
import json, os, sys
path, shim, prev = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    with open(path) as fh:
        settings = json.load(fh)
except Exception:
    sys.exit(0)
line = settings.get("statusLine") or {}
if line.get("command") != shim:
    sys.exit(0)
if prev and os.path.exists(prev):
    line["command"] = prev
    settings["statusLine"] = line
    print("  statusLine restored to %s" % prev)
else:
    settings.pop("statusLine", None)
    print("  statusLine removed")
tmp = path + ".tmp"
with open(tmp, "w") as fh:
    json.dump(settings, fh, indent=2)
    fh.write("\n")
os.replace(tmp, path)
PY
    rm -f "$SHIM"
fi

rm -rf "$HOME/.cache/tokenbar"
echo "TokenBar removed."
