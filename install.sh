#!/bin/bash
# Build the helpers, link this checkout into Hammerspoon and add the loader to
# ~/.hammerspoon/init.lua. Safe to run again after an update.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HS_DIR="$HOME/.hammerspoon"
MODULE_DIR="$HS_DIR/tile4x"
AGENT_LABEL="com.spencer817.tile4x.hammerspoon"
AGENT_PLIST="$HOME/Library/LaunchAgents/$AGENT_LABEL.plist"
MARK_BEGIN="# >>> tile4x (managed by install.sh)"
MARK_END="# <<< tile4x"

die() { echo "error: $*" >&2; exit 1; }
step() { echo; echo "==> $*"; }

[[ "$(uname -s)" == "Darwin" ]] || die "tile4x only runs on macOS"

step "Checking dependencies"
command -v clang >/dev/null 2>&1 || die "clang not found. Install the Xcode Command Line Tools: xcode-select --install"
if [[ ! -d /Applications/Hammerspoon.app ]]; then
    echo "warning: Hammerspoon is not in /Applications."
    echo "         Install it with: brew install --cask hammerspoon"
fi

step "Building spacectl"
clang -fobjc-arc -O2 -Wall \
    -framework Foundation -framework AppKit -framework CoreGraphics \
    -o "$REPO/spacectl" "$REPO/spacectl.m"

step "Building countdown"
clang -fobjc-arc -O2 -Wall -framework AppKit -o "$REPO/countdown" "$REPO/countdown.m"

step "Checking this macOS"
if ! "$REPO/spacectl" check; then
    die "spacectl reported missing APIs on this macOS (see the JSON above); tile4x will not work here"
fi

step "Configuring screen recording prompts"
screen_rc=0
screen_msg=$("$REPO/spacectl" screen-allow 2>&1) || screen_rc=$?
if [[ $screen_rc -eq 0 ]]; then
    echo "extended replayd's approval cache for Hammerspoon and spacectl"
else
    echo "note: periodic Screen Recording prompts are not suppressed yet."
    echo "      macOS has no permanent \"Always Allow\" option for Screen Recording;"
    echo "      tile4x extends replayd's approval cache and refreshes it daily."
    echo "      Grant Full Disk Access to Hammerspoon once:"
    echo "        System Settings > Privacy & Security > Full Disk Access > + > Hammerspoon"
    if [[ $screen_rc -eq 4 ]]; then
        echo "      then restart Hammerspoon (or run: $REPO/spacectl screen-allow)."
    else
        echo "      spacectl screen-allow failed (exit $screen_rc): $screen_msg"
    fi
    if [[ -t 0 && -t 1 ]]; then
        /usr/bin/open 'x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles' 2>/dev/null || true
    fi
fi

step "Linking the module"
mkdir -p "$HS_DIR"
if [[ -L "$MODULE_DIR" ]]; then
    rm "$MODULE_DIR"
elif [[ -e "$MODULE_DIR" ]]; then
    die "$MODULE_DIR exists and is not a symlink. Move it aside, then run this again."
fi
ln -s "$REPO" "$MODULE_DIR"
echo "linked $MODULE_DIR -> $REPO"

step "Adding the loader to init.lua"
touch "$HS_DIR/init.lua"
if grep -q "tile4x.init" "$HS_DIR/init.lua"; then
    echo "init.lua already loads tile4x, leaving it as it is"
else
    cat >> "$HS_DIR/init.lua" <<EOF

$MARK_BEGIN
do
    local ok, tile4x = pcall(require, "tile4x.init")
    if ok and tile4x then
        tile4x.start()
    else
        print("[tile4x] load failed: " .. tostring(tile4x))
    end
end
$MARK_END
EOF
    echo "appended loader to $HS_DIR/init.lua"
fi

step "Adding launch-at-login agent"
if [[ -d /Applications/Hammerspoon.app ]]; then
    mkdir -p "$HOME/Library/LaunchAgents"
    cat > "$AGENT_PLIST.tmp" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.spencer817.tile4x.hammerspoon</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/open</string>
        <string>-g</string>
        <string>-b</string>
        <string>org.hammerspoon.Hammerspoon</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
</dict>
</plist>
EOF
    mv "$AGENT_PLIST.tmp" "$AGENT_PLIST"
    echo "wrote $AGENT_PLIST"
    launchctl bootout "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null || true
    if launchctl bootstrap "gui/$(id -u)" "$AGENT_PLIST" 2>/dev/null; then
        echo "launch at login enabled"
    else
        echo "note: could not load the agent now; it will load at the next login"
    fi
else
    echo "warning: /Applications/Hammerspoon.app not found; skipping launch at login."
    echo "         Install Hammerspoon, then run ./install.sh again."
fi

echo
echo "Installed."
echo
echo "Next steps:"
echo "  1. Grant Accessibility permission:"
echo "     System Settings > Privacy & Security > Accessibility > Hammerspoon"
if [[ $screen_rc -ne 0 ]]; then
    echo "  2. Grant Full Disk Access permission (once, to stop the periodic Screen Recording prompts):"
    echo "     System Settings > Privacy & Security > Full Disk Access > Hammerspoon"
    echo "  3. Restart Hammerspoon (menu bar icon > Quit, then open it again)"
    echo "  4. Hold Cmd+Shift+X for 2 seconds"
else
    echo "  2. Restart Hammerspoon (menu bar icon > Quit, then open it again)"
    echo "  3. Hold Cmd+Shift+X for 2 seconds"
fi
echo
echo "Hammerspoon is now set to open at login, so tile4x is ready after a reboot."
echo "If the long-press does nothing after the reload, check the log:"
echo "  ~/Library/Logs/tile4x/tile4x.log"
