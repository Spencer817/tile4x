window.SCENE_DATA = {
 "windows": [
  {
   "id": "w0",
   "title": "fonts.lua — tile4x",
   "file": "lib/fonts.lua",
   "lang": "lua",
   "tabs": [
    "config.example.lua",
    "fonts.lua",
    "spacectl.m"
   ],
   "start": 308,
   "code": [
    "    -- it cannot be stolen before the app has read it.",
    "    --",
    "    -- This is what keeps the tiled desktop uniform: hover zoom only ever touches",
    "    -- the one window it was aimed at, so without it a window that was zoomed once",
    "    -- (or never) would keep a different font than its neighbours for the rest of",
    "    -- the session.",
    "    local function normalize_fonts(handles, ids, level)",
    "        if #ids == 0 then return 0 end",
    "        local st = state()",
    "        local front",
    "        do",
    "            local ok, fw = pcall(hs.window.focusedWindow)",
    "            if ok then front = fw end",
    "        end",
    "        local done = 0",
    "        for _, id in ipairs(ids) do",
    "            local w = handles[id]",
    "            if not w then",
    "                log(\"font: window %d is gone, skipped\", id)",
    "            else",
    "                -- A fullscreen window turns every keystroke into a no-op, and the",
    "                -- focus never reaches it: it is left to the fullscreen watcher,",
    "                -- which catches the window on the way out.",
    "                if fullscreen_now(w) then",
    "                    log(\"font: window %d is fullscreen, left to the fullscreen watcher\", id)",
    "                else",
    "                    pcall(function() w:focus() end)",
    "                    local focused = false",
    "                    for _ = 1, 30 do",
    "                        local ok, fw = pcall(hs.window.focusedWindow)",
    "                        local ok2, fid = pcall(function() return fw and fw:id() end)",
    "                        if ok and ok2 and fid == id then focused = true break end"
   ],
   "chat": [
    {
     "t": "user",
     "text": "Every tiled window should share one font size."
    },
    {
     "t": "tool",
     "text": "normalize_fonts",
     "meta": "lib/fonts.lua  +18 −4"
    },
    {
     "t": "text",
     "text": "All windows step to tile_zoom_level before they move, so the grid can’t mix fonts."
    },
    {
     "t": "thought",
     "text": "Thought 12s"
    }
   ]
  },
  {
   "id": "w1",
   "title": "spacectl.m — tile4x",
   "file": "spacectl.m",
   "lang": "objc",
   "tabs": [
    "spacectl.m",
    "init.lua",
    "countdown.m"
   ],
   "start": 291,
   "code": [
    "static int cmd_check(void) {",
    "    bool core = p_SLSMainConnectionID && p_SLSCopyManagedDisplaySpaces && p_SLSSpaceGetType;",
    "    bool create = p_syncPerform && objc_getClass(\"SLSBridgedSpaceCreateOperation\") &&",
    "                  objc_getClass(\"SLSBridgedSpaceSetNameOperation\");",
    "    bool move = p_asyncPerform && objc_getClass(\"SLSBridgedMoveWindowsToManagedSpaceOperation\") &&",
    "                objc_getClass(\"SLSBridgedManagedDisplaySetCurrentSpaceOperation\") &&",
    "                objc_getClass(\"SLSBridgedSpaceDestroyOperation\");",
    "    NSOperatingSystemVersion v = [[NSProcessInfo processInfo] operatingSystemVersion];",
    "    printf(\"{\\\"version\\\":\\\"%s\\\",\\\"macos\\\":\\\"%ld.%ld.%ld\\\",\\\"core\\\":%s,\\\"space\\\":%s,\\\"move\\\":%s}\\n\",",
    "           SPACECTL_VERSION, (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion,",
    "           core ? \"true\" : \"false\", create ? \"true\" : \"false\", move ? \"true\" : \"false\");",
    "    return (core && create && move) ? 0 : 3;",
    "}",
    "",
    "static int cmd_spaces(void) {",
    "    CFArrayRef displays = displays_snapshot();",
    "    if (!displays) fail(1, \"could not read spaces\");",
    "",
    "    printf(\"[\");",
    "    for (CFIndex i = 0; i < CFArrayGetCount(displays); i++) {",
    "        CFDictionaryRef display = CFArrayGetValueAtIndex(displays, i);",
    "        CFStringRef uuid = CFDictionaryGetValue(display, CFSTR(\"Display Identifier\"));",
    "        char ubuf[128] = {0};",
    "        if (uuid) CFStringGetCString(uuid, ubuf, sizeof(ubuf), kCFStringEncodingUTF8);",
    "        uint64_t current = uuid ? p_SLSManagedDisplayGetCurrentSpace(g_cid, uuid) : 0;",
    "        printf(\"%s{\\\"display\\\":\\\"%s\\\",\\\"current\\\":%llu,\\\"spaces\\\":[\", i ? \",\" : \"\", ubuf,",
    "               (unsigned long long)current);",
    "        CFArrayRef spaces = CFDictionaryGetValue(display, CFSTR(\"Spaces\"));",
    "        CFIndex count = spaces ? CFArrayGetCount(spaces) : 0;",
    "        for (CFIndex j = 0; j < count; j++) {",
    "            uint64_t sid = cf_dict_u64(CFArrayGetValueAtIndex(spaces, j), CFSTR(\"id64\"));",
    "            printf(\"%s{\\\"id\\\":%llu,\\\"type\\\":%d}\", j ? \",\" : \"\", (unsigned long long)sid, space_type(sid));",
    "        }",
    "        printf(\"]}\");",
    "    }",
    "    printf(\"]\\n\");"
   ],
   "chat": [
    {
     "t": "user",
     "text": "Can this move windows between Spaces with SIP on?"
    },
    {
     "t": "tool",
     "text": "spacectl check",
     "meta": "core ✓   move ✓"
    },
    {
     "t": "text",
     "text": "Yes. The bridged SkyLight operations are resolved from the shared cache at runtime."
    },
    {
     "t": "thought",
     "text": "Thought 8s"
    }
   ]
  },
  {
   "id": "w2",
   "title": "countdown.m — tile4x",
   "file": "countdown.m",
   "lang": "objc",
   "tabs": [
    "countdown.m",
    "init.lua",
    "README.md"
   ],
   "start": 1,
   "code": [
    "#import <AppKit/AppKit.h>",
    "#include <math.h>",
    "",
    "// Use the same monotonic clock as hs.timer.absoluteTime(), so launching the",
    "// panel doesn't add to the hold duration or leave it behind Mission Control.",
    "static double uptime(void) {",
    "    return NSProcessInfo.processInfo.systemUptime;",
    "}",
    "",
    "@interface CountdownView : NSView",
    "@property double duration;",
    "@property double deadline;",
    "@end",
    "",
    "@implementation CountdownView",
    "- (void)drawRect:(NSRect)dirtyRect {",
    "    double remaining = fmax(0, self.deadline - uptime());",
    "    double fraction = fmax(0, 1 - remaining / self.duration);",
    "    NSPoint center = NSMakePoint(NSMidX(self.bounds), NSMidY(self.bounds));",
    "    CGFloat base = fmin(NSWidth(self.bounds), NSHeight(self.bounds));",
    "    CGFloat unit = base > 0 ? base / 80.0 : 1.0;",
    "    CGFloat radius = fmax(1.0, center.x - 6 * unit);",
    "    NSColor *ink = NSColor.labelColor;",
    "    NSBezierPath *ring = [NSBezierPath bezierPath];",
    "    ring.lineWidth = fmax(1.0, 2.5 * unit);",
    "    ring.lineCapStyle = NSLineCapStyleRound;",
    "    [ring appendBezierPathWithArcWithCenter:center radius:radius startAngle:90 endAngle:-270 clockwise:YES];",
    "    [[ink colorWithAlphaComponent:0.14] setStroke];",
    "    [ring stroke];",
    "    [ring removeAllPoints];",
    "    [ring appendBezierPathWithArcWithCenter:center radius:radius startAngle:90 endAngle:90-360*fraction clockwise:YES];",
    "    [ink setStroke];",
    "    [ring stroke];",
    "",
    "    NSString *text = [NSString stringWithFormat:@\"%.1f\", ceil(remaining * 10) / 10];",
    "    CGFloat fontSize = fmax(7.0, (text.length > 3 ? 19 : 24) * unit);",
    "    NSFont *font = [NSFont monospacedDigitSystemFontOfSize:fontSize weight:NSFontWeightMedium];",
    "    NSDictionary *attrs = @{NSFontAttributeName:font, NSForegroundColorAttributeName:ink};"
   ],
   "chat": [
    {
     "t": "user",
     "text": "The hold ring should count the remaining seconds."
    },
    {
     "t": "text",
     "text": "The arc starts at 12 o’clock and fills while the key is held."
    },
    {
     "t": "code",
     "text": "ceil(remaining * 10) / 10"
    },
    {
     "t": "thought",
     "text": "Thought 6s"
    }
   ]
  },
  {
   "id": "w3",
   "title": "README.md — tile4x",
   "file": "README.md",
   "lang": "md",
   "tabs": [
    "README.md",
    "config.example.lua"
   ],
   "start": 1,
   "code": [
    "# tile4x",
    "",
    "Hold a hotkey for a second and a half and the windows of the apps you care",
    "about move to brand-new, empty desktops and snap into a grid. Hold it again and",
    "they go back to the desktop they came from, at the positions they had.",
    "",
    "It is a [Hammerspoon](https://www.hammerspoon.io) module with two Objective-C",
    "helpers: `spacectl` moves windows between Spaces and `countdown` displays the hold timer.",
    "",
    "## Launch video",
    "",
    "[![tile4x launch video](media/tile4x-launch-poster.jpg)](media/tile4x-launch.mp4)",
    "",
    "[Watch the 39-second launch video](media/tile4x-launch.mp4) (1080p, with sound).",
    "It is rendered from `media/scene.html`; the render, audio and data scripts live",
    "in [`media/`](media/).",
    "",
    "## Requirements",
    "",
    "- macOS. Verified on **27.2** only; see [Limitations](#limitations).",
    "- [Hammerspoon](https://www.hammerspoon.io) (`brew install --cask hammerspoon`).",
    "- Xcode Command Line Tools (`xcode-select --install`) to build both helpers.",
    "",
    "## Install",
    "",
    "```sh",
    "git clone https://github.com/Spencer817/tile4x.git",
    "cd tile4x",
    "./install.sh",
    "```",
    "",
    "The script builds both helpers, runs the `spacectl` self-check, symlinks the checkout to",
    "`~/.hammerspoon/tile4x` and appends a loader to `~/.hammerspoon/init.lua`.",
    "Re-run it after pulling updates.",
    "",
    "Then:",
    "",
    "1. Grant **Accessibility** permission: System Settings → Privacy & Security →"
   ],
   "chat": [
    {
     "t": "user",
     "text": "Write a README someone can install from in one minute."
    },
    {
     "t": "tool",
     "text": "README.md",
     "meta": "3 sections  +64 −2"
    },
    {
     "t": "text",
     "text": "Added Requirements, Install and Use, with the hotkey and zoom behaviour."
    },
    {
     "t": "thought",
     "text": "Thought 21s"
    }
   ]
  },
  {
   "id": "w4",
   "title": "config.example.lua — tile4x",
   "file": "config.example.lua",
   "lang": "lua",
   "tabs": [
    "config.example.lua",
    "init.lua"
   ],
   "start": 1,
   "code": [
    "-- tile4x configuration.",
    "--",
    "-- Copy this file to config.lua in the same directory and edit it. config.lua",
    "-- is ignored by git, so your local settings never end up in a commit.",
    "-- Every key is optional; anything left out falls back to the default below.",
    "",
    "return {",
    "    -- Bundle identifiers of the apps whose windows get tiled (up to four).",
    "    -- Find one with:  osascript -e 'id of app \"SomeApp\"'",
    "    apps = { \"com.todesktop.230313mzl4w4u92\" },  -- Cursor",
    "",
    "    -- How long the hotkey has to be held, in seconds. Fractions are fine.",
    "    hold_seconds = 1.5,",
    "",
    "    -- Gap between the tiled windows, in points.",
    "    gap = 4,",
    "",
    "    -- Modifiers: cmd, shift, alt, ctrl, fn. They may be pressed in any order,",
    "    -- before or after the key.",
    "    hotkey = { mods = { \"cmd\", \"shift\" }, key = \"x\" },",
    "",
    "    -- On the tiled desktop, fills the window under the mouse with the whole",
    "    -- tiled area; press again to put it back. Modifiers must match exactly, so",
    "    -- Option+Shift+X still reaches the app.",
    "    zoom_hotkey = { mods = { \"alt\" }, key = \"x\" },",
    "",
    "    -- Interface zoom (font size) the tiled windows use, as a number of steps",
    "    -- from Cursor's default: -2 means two steps smaller than default. Entering",
    "    -- the tiled desktop sets every window it moves to this level, so they all",
    "    -- share one font. Zooming a window in resets it to the default (0). Clamped",
    "    -- to -5..5.",
    "    tile_zoom_level = -2,",
    "",
    "    -- Interface zoom the windows get back when they leave the tiled desktop.",
    "    -- 0 is Cursor's default. tile4x cannot read a window's zoom level back, so",
    "    -- it sets this on every window it restores: a zoom you made by hand in one",
    "    -- of these windows is overwritten. Clamped to -5..5.",
    "    home_zoom_level = 0,",
    "}"
   ],
   "chat": [
    {
     "t": "user",
     "text": "Keep local settings out of git."
    },
    {
     "t": "tool",
     "text": ".gitignore",
     "meta": "+1  config.lua"
    },
    {
     "t": "text",
     "text": "config.lua is ignored; config.example.lua documents every optional key."
    },
    {
     "t": "thought",
     "text": "Thought 5s"
    }
   ]
  },
  {
   "id": "w5",
   "title": "install.sh — tile4x",
   "file": "install.sh",
   "lang": "bash",
   "tabs": [
    "install.sh",
    "uninstall.sh"
   ],
   "start": 1,
   "code": [
    "#!/bin/bash",
    "# Build the helpers, link this checkout into Hammerspoon and add the loader to",
    "# ~/.hammerspoon/init.lua. Safe to run again after an update.",
    "set -euo pipefail",
    "",
    "REPO=\"$(cd \"$(dirname \"${BASH_SOURCE[0]}\")\" && pwd)\"",
    "HS_DIR=\"$HOME/.hammerspoon\"",
    "MODULE_DIR=\"$HS_DIR/tile4x\"",
    "MARK_BEGIN=\"# >>> tile4x (managed by install.sh)\"",
    "MARK_END=\"# <<< tile4x\"",
    "",
    "die() { echo \"error: $*\" >&2; exit 1; }",
    "step() { echo; echo \"==> $*\"; }",
    "",
    "[[ \"$(uname -s)\" == \"Darwin\" ]] || die \"tile4x only runs on macOS\"",
    "",
    "step \"Checking dependencies\"",
    "command -v clang >/dev/null 2>&1 || die \"clang not found. Install the Xcode Command Line Tools: xcode-select --install\"",
    "if [[ ! -d /Applications/Hammerspoon.app ]]; then",
    "    echo \"warning: Hammerspoon is not in /Applications.\"",
    "    echo \"         Install it with: brew install --cask hammerspoon\"",
    "fi",
    "",
    "step \"Building spacectl\"",
    "clang -fobjc-arc -O2 -Wall \\",
    "    -framework Foundation -framework AppKit -framework CoreGraphics \\",
    "    -o \"$REPO/spacectl\" \"$REPO/spacectl.m\"",
    "",
    "step \"Building countdown\"",
    "clang -fobjc-arc -O2 -Wall -framework AppKit -o \"$REPO/countdown\" \"$REPO/countdown.m\"",
    "",
    "step \"Checking this macOS\"",
    "if ! \"$REPO/spacectl\" check; then",
    "    die \"spacectl reported missing APIs on this macOS (see the JSON above); tile4x will not work here\"",
    "fi"
   ],
   "chat": [
    {
     "t": "user",
     "text": "Make install one command, safe to run twice."
    },
    {
     "t": "tool",
     "text": "install.sh",
     "meta": "build, check, link"
    },
    {
     "t": "text",
     "text": "The script builds both helpers, runs spacectl check and links the checkout into Hammerspoon."
    },
    {
     "t": "thought",
     "text": "Thought 9s"
    }
   ]
  }
 ]
};
