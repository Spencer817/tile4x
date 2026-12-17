#!/usr/bin/env python3
"""Slice real tile4x sources into media/data.js for the launch video."""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

def lines(name, start, end):
    src = (ROOT / name).read_text().splitlines()
    return src[start - 1:end]

windows = [
    {
        "id": "w0",
        "title": "fonts.lua \u2014 tile4x",
        "file": "lib/fonts.lua",
        "lang": "lua",
        "tabs": ["config.example.lua", "fonts.lua", "spacectl.m"],
        "start": 308,
        "code": lines("lib/fonts.lua", 308, 339),
        "chat": [
            {"t": "user", "text": "Every tiled window should share one font size."},
            {"t": "tool", "text": "normalize_fonts", "meta": "lib/fonts.lua  +18 \u22124"},
            {"t": "text", "text": "All windows step to tile_zoom_level before they move, so the grid can\u2019t mix fonts."},
            {"t": "thought", "text": "Thought 12s"},
        ],
    },
    {
        "id": "w1",
        "title": "spacectl.m \u2014 tile4x",
        "file": "spacectl.m",
        "lang": "objc",
        "tabs": ["spacectl.m", "init.lua", "countdown.m"],
        "start": 291,
        "code": lines("spacectl.m", 291, 326),
        "chat": [
            {"t": "user", "text": "Can this move windows between Spaces with SIP on?"},
            {"t": "tool", "text": "spacectl check", "meta": "core \u2713   move \u2713"},
            {"t": "text", "text": "Yes. The bridged SkyLight operations are resolved from the shared cache at runtime."},
            {"t": "thought", "text": "Thought 8s"},
        ],
    },
    {
        "id": "w2",
        "title": "countdown.m \u2014 tile4x",
        "file": "countdown.m",
        "lang": "objc",
        "tabs": ["countdown.m", "init.lua", "README.md"],
        "start": 1,
        "code": lines("countdown.m", 1, 38),
        "chat": [
            {"t": "user", "text": "The hold ring should count the remaining seconds."},
            {"t": "text", "text": "The arc starts at 12 o\u2019clock and fills while the key is held."},
            {"t": "code", "text": "ceil(remaining * 10) / 10"},
            {"t": "thought", "text": "Thought 6s"},
        ],
    },
    {
        "id": "w3",
        "title": "README.md \u2014 tile4x",
        "file": "README.md",
        "lang": "md",
        "tabs": ["README.md", "config.example.lua"],
        "start": 1,
        "code": lines("README.md", 1, 38),
        "chat": [
            {"t": "user", "text": "Write a README someone can install from in one minute."},
            {"t": "tool", "text": "README.md", "meta": "3 sections  +64 \u22122"},
            {"t": "text", "text": "Added Requirements, Install and Use, with the hotkey and zoom behaviour."},
            {"t": "thought", "text": "Thought 21s"},
        ],
    },
    {
        "id": "w4",
        "title": "config.example.lua \u2014 tile4x",
        "file": "config.example.lua",
        "lang": "lua",
        "tabs": ["config.example.lua", "init.lua"],
        "start": 1,
        "code": lines("config.example.lua", 1, 39),
        "chat": [
            {"t": "user", "text": "Keep local settings out of git."},
            {"t": "tool", "text": ".gitignore", "meta": "+1  config.lua"},
            {"t": "text", "text": "config.lua is ignored; config.example.lua documents every optional key."},
            {"t": "thought", "text": "Thought 5s"},
        ],
    },
    {
        "id": "w5",
        "title": "install.sh \u2014 tile4x",
        "file": "install.sh",
        "lang": "bash",
        "tabs": ["install.sh", "uninstall.sh"],
        "start": 1,
        "code": lines("install.sh", 1, 35),
        "chat": [
            {"t": "user", "text": "Make install one command, safe to run twice."},
            {"t": "tool", "text": "install.sh", "meta": "build, check, link"},
            {"t": "text", "text": "The script builds both helpers, runs spacectl check and links the checkout into Hammerspoon."},
            {"t": "thought", "text": "Thought 9s"},
        ],
    },
]

out = Path(__file__).resolve().parent / "data.js"
out.write_text("window.SCENE_DATA = " + json.dumps({"windows": windows}, ensure_ascii=False, indent=1) + ";\n")
print("wrote", out, "with", len(windows), "windows")
