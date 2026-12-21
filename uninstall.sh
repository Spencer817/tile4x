#!/bin/bash
# Remove the symlink and the loader block that install.sh added. Leaves the
# checkout, the runtime state and the log alone.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HS_DIR="$HOME/.hammerspoon"
MODULE_DIR="$HS_DIR/tile4x"
AGENT_LABEL="com.spencer817.tile4x.hammerspoon"
AGENT_PLIST="$HOME/Library/LaunchAgents/$AGENT_LABEL.plist"
MARK_BEGIN="# >>> tile4x (managed by install.sh)"
MARK_END="# <<< tile4x"

die() { echo "error: $*" >&2; exit 1; }

STATE_FILE="$HOME/Library/Application Support/tile4x/state.json"
if [[ -f "$STATE_FILE" ]]; then
    echo "note: windows are currently tiled on a temporary desktop."
    echo "      Hold the hotkey once to put them back before removing tile4x,"
    echo "      otherwise that desktop stays behind."
    echo
fi

if [[ -L "$MODULE_DIR" ]]; then
    target="$(readlink "$MODULE_DIR")"
    if [[ "$target" == "$REPO" ]]; then
        rm "$MODULE_DIR"
        echo "removed symlink $MODULE_DIR"
    else
        echo "$MODULE_DIR points to $target, not this checkout; leaving it"
    fi
elif [[ -e "$MODULE_DIR" ]]; then
    echo "$MODULE_DIR is a real directory, not a symlink; remove it by hand if you want"
fi

if [[ -f "$HS_DIR/init.lua" ]] && grep -qF "$MARK_BEGIN" "$HS_DIR/init.lua"; then
    awk -v b="$MARK_BEGIN" -v e="$MARK_END" '
        $0 == b { skip = 1; next }
        $0 == e { skip = 0; next }
        !skip { print }
    ' "$HS_DIR/init.lua" > "$HS_DIR/init.lua.tmp"
    mv "$HS_DIR/init.lua.tmp" "$HS_DIR/init.lua"
    echo "removed the loader block from $HS_DIR/init.lua"
elif [[ -f "$HS_DIR/init.lua" ]]; then
    echo "init.lua has no block installed by install.sh; remove any tile4x lines by hand"
fi

if [[ -f "$AGENT_PLIST" ]]; then
    launchctl bootout "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null || true
    rm -f "$AGENT_PLIST"
    echo "removed $AGENT_PLIST (launch at login)"
fi

cat <<'EOF'

Uninstalled. Reload Hammerspoon to drop the hotkey.

Left in place (delete them if you want a clean slate):
  ~/Library/Application Support/tile4x
  ~/Library/Logs/tile4x
EOF
