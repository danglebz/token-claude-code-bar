#!/bin/bash
# Claude Code statusLine shim for TokenBar.
#
# Claude Code keeps its rate limits in memory and only ever hands them out here,
# on stdin, once per statusline render. We snapshot them for the Touch Bar app
# and then hand the same payload to whatever statusline script was configured
# before, so the prompt keeps rendering exactly as it did.

set -u

# Hooks can be invoked with a stripped environment, so recover HOME rather than
# assuming it.
if [ -z "${HOME:-}" ]; then
    HOME="$(/usr/bin/dscl . -read "/Users/$(/usr/bin/whoami)" NFSHomeDirectory 2>/dev/null \
        | /usr/bin/awk '{print $2}')"
fi
export HOME
export PATH="/opt/homebrew/bin:/usr/bin:/bin"

JQ="/usr/bin/jq"
SNAP_DIR="$HOME/.cache/tokenbar"
SNAP="$SNAP_DIR/claude.json"
NEXT="$HOME/bin/cc-statusline.sh"   # the previously configured statusline

INPUT=$(cat)

# Snapshot: never let a jq hiccup break the user's prompt.
if [ -x "$JQ" ]; then
  mkdir -p "$SNAP_DIR" 2>/dev/null
  if printf '%s' "$INPUT" | "$JQ" -c '
      {
        ts: (now | floor),
        model: (.model.display_name // null),
        gauges: [
          (.rate_limits.five_hour  // empty | select(.used_percentage != null)
            | {label: "5h", pct: .used_percentage, resets: (.resets_at // null)}),
          (.rate_limits.seven_day // empty | select(.used_percentage != null)
            | {label: "7d", pct: .used_percentage, resets: (.resets_at // null)})
        ]
      }
      | select(.gauges | length > 0)
    ' > "$SNAP.tmp" 2>/dev/null && [ -s "$SNAP.tmp" ]; then
    mv -f "$SNAP.tmp" "$SNAP"
  else
    rm -f "$SNAP.tmp"
  fi
fi

# Delegate. If the previous script is gone, fall back to a minimal line so the
# statusline never renders empty.
if [ -x "$NEXT" ]; then
  printf '%s' "$INPUT" | "$NEXT"
elif [ -x "$JQ" ]; then
  printf '%s' "$INPUT" | "$JQ" -r '[(.model.display_name // empty),
    (.workspace.current_dir // empty | split("/") | last)] | join(" · ")'
fi
