#!/bin/bash
# Build the helpers, link this checkout into Hammerspoon and add the loader to
# ~/.hammerspoon/init.lua. Safe to run again after an update.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HS_DIR="$HOME/.hammerspoon"
MODULE_DIR="$HS_DIR/tile4x"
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

cat <<'EOF'

Installed.

Next steps:
  1. Grant Accessibility permission:
     System Settings > Privacy & Security > Accessibility > Hammerspoon
  2. Reload Hammerspoon (menu bar icon > Reload Config)
  3. Hold Cmd+Shift+X for 2 seconds

If the long-press does nothing after the reload, check the log:
  ~/Library/Logs/tile4x/tile4x.log
EOF
