-- tile4x configuration.
--
-- Copy this file to config.lua in the same directory and edit it. config.lua
-- is ignored by git, so your local settings never end up in a commit.
-- Every key is optional; anything left out falls back to the default below.

return {
    -- Bundle identifiers of the apps whose windows get tiled (up to four).
    -- Find one with:  osascript -e 'id of app "SomeApp"'
    apps = { "com.todesktop.230313mzl4w4u92" },  -- Cursor

    -- How long the hotkey has to be held, in seconds. Fractions are fine.
    hold_seconds = 1.5,

    -- Gap between the tiled windows, in points.
    gap = 4,

    -- Modifiers: cmd, shift, alt, ctrl, fn. They may be pressed in any order,
    -- before or after the key.
    hotkey = { mods = { "cmd", "shift" }, key = "x" },

    -- On the tiled desktop, fills the window under the mouse with the whole
    -- tiled area; press again to put it back. Modifiers must match exactly, so
    -- Option+Shift+X still reaches the app.
    zoom_hotkey = { mods = { "alt" }, key = "x" },

    -- Interface zoom (font size) the tiled windows use, as a number of steps
    -- from Cursor's default: -2 means two steps smaller than default. Entering
    -- the tiled desktop sets every window it moves to this level, so they all
    -- share one font. Zooming a window in resets it to the default (0). Clamped
    -- to -5..5.
    tile_zoom_level = -2,

    -- Interface zoom the windows get back when they leave the tiled desktop.
    -- 0 is Cursor's default. tile4x cannot read a window's zoom level back, so
    -- it sets this on every window it restores: a zoom you made by hand in one
    -- of these windows is overwritten. Clamped to -5..5.
    home_zoom_level = 0,
}
