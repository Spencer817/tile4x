# tile4x

Hold a hotkey for a second and a half and the windows of the apps you care
about move to brand-new, empty desktops and snap into a grid. Hold it again and
they go back to the desktop they came from, at the positions they had.

It is a [Hammerspoon](https://www.hammerspoon.io) module with two Objective-C
helpers: `spacectl` moves windows between Spaces and `countdown` displays the hold timer.

## Launch video

https://github.com/user-attachments/assets/5971c7e9-9096-4b8b-985e-eebb71216728

[Download the 39-second launch video](media/tile4x-launch.mp4?raw=1) (1080p, 60 fps, with sound).
It is rendered from `media/scene.html`; the render, audio and data scripts live
in [`media/`](media/).

## Requirements

- macOS. Verified on **27.2** only; see [Limitations](#limitations).
- [Hammerspoon](https://www.hammerspoon.io) (`brew install --cask hammerspoon`).
- Xcode Command Line Tools (`xcode-select --install`) to build both helpers.

## Install

```sh
git clone https://github.com/Spencer817/tile4x.git
cd tile4x
./install.sh
```

The script builds both helpers, runs the `spacectl` self-check, symlinks the checkout to
`~/.hammerspoon/tile4x`, appends a loader to `~/.hammerspoon/init.lua` and installs a
LaunchAgent that opens Hammerspoon at login, so tile4x is ready after a reboot.
Re-run it after pulling updates.

Then:

1. Grant **Accessibility** permission: System Settings → Privacy & Security →
   Accessibility → Hammerspoon.
2. Optionally grant **Screen Recording** permission (same pane). Option+X uses
   it to find the Agent chat box in the window's own picture, so the box keeps
   its share of the window when it zooms; without it the zoom still works, it
   just leaves the box where Cursor puts it.
3. To stop macOS from periodically asking about Screen Recording, grant
   **Full Disk Access** to Hammerspoon (same pane). macOS 27.2 has no permanent
   "Always Allow" option for Screen Recording; tile4x extends `replayd`'s
   approval cache for Hammerspoon and refreshes it daily while running.
   `spacectl screen-allow --check` shows the cached entries.
4. Restart Hammerspoon (menu bar icon → Quit, then open it again).

On load, tile4x checks that everything it needs is present. If something is
missing it shows the reason on screen instead of failing silently later.

## Use

- **Hold Cmd+Shift+X for 1.5 seconds**: the windows of the configured apps move to
  new desktops and are tiled there. Four windows fill one desktop with a 2×2
  grid; more windows add desktops, four per desktop. A remainder of two or three
  gets a desktop of its own (two side-by-side columns, or one full-height column
  plus two stacked on the right). A lone remainder window is the one you used
  least recently, and it stays where it is. So 5 windows = one desktop of four
  plus one left behind, 6 = 4 + 2, 7 = 4 + 3, 8 = 4 + 4.
- **Hold it again**: the windows go back to their original desktop and frames,
  and every temporary desktop is deleted.
- **Open another window of a configured app while tiled**: it is picked up
  automatically after a short pause and fitted into the layout. It joins the
  first tiled desktop that still has room (2→3 or 3→4 windows): a third window
  fills the bottom-right tile, and a fourth goes bottom-left, right below the
  full-height left window, which shrinks to the top-left tile while the right
  column stays in place. If
  every tiled desktop is full and a window was left on the home desktop, the
  new window and that left-behind window move into a new desktop together
  (4+1 becomes 4+2). If every desktop is full and nothing is left behind, the
  new window becomes the window left on the home desktop (moved back there if
  it appeared on a tiled one). Several new windows opened together are handled
  in order. The view switches to the desktop where the new window ended up, and
  holding the hotkey still restores every window — including windows adopted
  this way — to its original desktop, frame and font.
- **Close a tiled window**: its desktop reflows so the remaining windows fill
  it again. Closing one of four stretches the left column back to full height:
  closing a right-hand window leaves the top-left window stretched over the
  left side, while closing the top-left window moves the bottom-left window up
  into the full-height left column and leaves the right column where it is.
  Closing down to two side-by-side columns, or one full-screen window, works
  the same way. Closing the last window of a desktop deletes that desktop, and
  closing the last tiled window ends the session, putting your Dock and Stage
  Manager settings back on the home desktop.
- **Option+X while pointing at a window** (tiled desktops only): that window
  fills the whole tiled area and its interface zoom goes back to the app's
  default size. Press it again to put it back where it was, with the small
  `tile_zoom_level` font. The divider between the editor and the Agent chat box
  — the panel with the input row at the bottom, immediately left of the chat
  list — keeps its share of the window: Cursor sizes the panes in fixed page
  pixels, so tile4x slides that divider once after the resize. The chat list on
  the other side is never dragged. The frame changes with no animation, so it
  is immediate; the divider follows a moment later. Everywhere else Option+X is
  left alone.

Every window that gets tiled is set to `tile_zoom_level` on the way in, and to
`home_zoom_level` on the way out, so a window that was zoomed in once cannot
come back with a different font than its neighbours. That goes for a window
that went fullscreen too: while it is fullscreen its own zoom shortcuts are
swallowed by the app, so it keeps whatever font it had, and the moment it
leaves fullscreen it is stepped back to the level of the desktop it is on
(`tile_zoom_level` on a tiled one) and put back on its tile. Leaving fullscreen
is noticed through the window filter, and — since an Electron window does not
always report the move — through the Space switch as well. A window that is
fullscreen when a tiling or a restore starts is taken out of fullscreen first,
because nothing reaches such a window while it hides its desktop. Option+X on a
window that is fullscreen is left to the app.

Minimized windows are skipped. Windows are grouped by how
recently you used them — the four you touched last go to the first new desktop —
while each desktop's grid is filled by position, so a window does not jump
across the screen.

The window that is left behind is remembered, so it is the same window after
the app restarts: window ids are handed out per process, and a restarted app
comes back with an order that has nothing to do with the one you had. The
memory is keyed on the project part of the window title — Cursor titles read
`<file> — <project>`, and the file changes as you work while the project does
not. It lives in `~/Library/Application Support/tile4x/memory.json`; delete
that file to go back to leaving the least recently used window behind, and a
window that no longer exists simply stops being matched.

If the app quits while its windows are tiled, the record of the tiled desktops
no longer describes anything — its windows come back with new ids, on the
original desktop. The next long-press notices that, deletes the leftover empty
desktops and tiles, instead of spending the press on restoring nothing.

The modifiers can be pressed in any order, before or after the key. In configured
apps, pressing X first defers it until key release, the next keystroke or auto-repeat.
Completing the chord before then discards the pending X. A quick tap
(under 300 ms, modifiers first) sends the shortcut once on key release. A longer
press is reserved for tile4x: releasing before the countdown finishes cancels it
without triggering the app shortcut. A ring shows the remaining seconds.
Run `./countdown` to preview it without moving windows. It uses native Liquid Glass
on macOS 26+ when built with the macOS 26+ SDK, and standard HUD blur otherwise.

## Configure

```sh
cp config.example.lua config.lua
```

`config.lua` is ignored by git. Every key is optional:

| Key | Default | Meaning |
| --- | --- | --- |
| `apps` | `{ "com.todesktop.230313mzl4w4u92" }` (Cursor) | Bundle ids of the apps to tile. Find one with `osascript -e 'id of app "SomeApp"'`. |
| `hold_seconds` | `1.5` | How long the hotkey must be held. Fractions are fine. |
| `gap` | `4` | Gap between tiled windows, in points. |
| `hotkey` | `{ mods = { "cmd", "shift" }, key = "x" }` | Modifiers (`cmd`, `shift`, `alt`, `ctrl`, `fn`) and key. |
| `zoom_hotkey` | `{ mods = { "alt" }, key = "x" }` | Hover zoom on the tiled desktop. |
| `tile_zoom_level` | `-2` | Interface zoom of the tiled windows, in steps from the app default (`0`). Every window that gets tiled is set to this level, so they all share one font. Hover zoom resets a window to `0`. |
| `home_zoom_level` | `0` | Interface zoom every window is set back to when it leaves the tiled desktop. `0` is the app default. |

Reload Hammerspoon after changing it.

## How it works

- The new desktops are created by pressing Mission Control's "+" button over the
  Accessibility API, once per desktop. Creating them through the private Space
  API instead produced a desktop with no wallpaper, where other Spaces' windows
  showed through.
- `spacectl` moves windows between Spaces through SkyLight.
- Switching desktops is done by pressing the desktop thumbnail in Mission
  Control.
- The Dock is hidden on every tiled desktop. macOS has one global Dock
  auto-hide setting, so tile4x turns it on while a tiled desktop is showing
  and puts back your own setting on every other desktop, including when you
  swipe between them.
- Stage Manager is treated the same way. It is one global setting too, so
  tile4x switches it off before recording the window frames, keeps it off on the
  tiled desktops, and puts back your own setting on every other desktop. Your
  main desktop keeps Stage Manager.
- Tile edges come from the active screen's own geometry: full width and bottom,
  with the top inset taken from the menu bar/notch, so different resolutions,
  Retina scales, rotations and menu-bar sizes all derive non-overlapping tile
  rects. On a small screen the centre gap shrinks towards zero (down to a
  full-bleed 2x2)
  before the two halves would get narrower than the apps' 400x270 minimum; a
  very narrow/tall or short/wide screen falls back to a single column or row
  when that is what keeps each tile at least that large.
- Screen parameter changes (resolution, rotation, display arrangement) are
  debounced and the stored tiles are recomputed for the new usable area; the
  tiled desktop in front is corrected in place. Restoring home frames fits
  each window back onto its recorded screen, or clamps it inside an available
  screen if the original display is gone or has shrunk, keeping the menu bar
  clear.
- A frame written while the Dock is visible is clamped to the area above it, so
  full-height tiles are placed again once the first tiled desktop is in front
  and its Dock is hidden, before the user ever switches to the other desktops.
  Some apps also ignore a frame written while their window sits on a desktop
  that is not showing, so switching to a tiled desktop re-checks that
  desktop's windows and corrects the ones that did not take the frame.
- Cursor sizes its panes in fixed page pixels, so a bigger window at the same
  font — and a font change — moves the divider between the editor and the Agent
  chat box to a different share of the window. Option+X finds the box by its
  input row — the one wide, slightly brighter band at the bottom that only the
  chat box has — and drags the divider on the box's left to the share that
  divider had before the zoom. The chat list beside it is left alone: its width
  is Cursor's own, and a picture without that input row is left as it is rather
  than guessed at from the other lines. The input row only counts inside the
  chat box, the panel immediately left of the chat list at the window's right
  edge:
  a bright row in the editor — a video preview's controls, a terminal, a
  picture — is not a composer, and dragging the line beside it would widen the
  wrong panel, such as the git sidebar.
- The interface zoom is per window and only the app's frontmost window takes the
  shortcuts, so entering and leaving raise each window in turn, reset its zoom
  with Cmd+Numpad0 and step it to the level asked for. That takes a moment per
  window, and a window that never takes the focus is left as it is. A
  fullscreen window cannot take the focus — the Space switch would take the
  screen — so it is stepped only after it leaves fullscreen, which the module
  watches for (and polls for after a Space switch, in case the window filter
  misses the move).
- The chat box is read from the window's picture before each Option+X zoom, and
  once more after Cursor has redrawn at the new zoom level: the divider is
  dragged once from where the new layout puts it to the place that keeps its
  share, then the result is read back once. Cursor clamps the divider at its
  narrowest and widest; a target it cannot reach is left clamped instead of
  being dragged at again, so the window and pointer do not jitter in a retry
  loop. Without Screen Recording (or when the picture has no chat box) the zoom
  changes the frame and font only.
- State is written before any window moves, and again after each desktop is
  created. If any step fails — or Hammerspoon is reloaded mid-run — the next
  start puts everything back and removes the temporary desktops.
- Restoring does not rely on the window ids saved earlier: windows are found by
  the desktop they are on, so they still come back after an app restarts and
  hands out new ids.

## Files

| Path | What |
| --- | --- |
| `~/.hammerspoon/tile4x` | Symlink to this checkout. |
| `~/Library/LaunchAgents/com.spencer817.tile4x.hammerspoon.plist` | Opens Hammerspoon at login. |
| `~/Library/Application Support/tile4x/state.json` | The current tiling session. |
| `~/Library/Application Support/tile4x/ScreenCaptureApprovals.backup.plist` | Original Screen Recording approval cache, saved by `spacectl screen-allow`. |
| `~/Library/Logs/tile4x/tile4x.log` | Log, truncated at 200 KB. |

## Troubleshooting

- **Nothing happens on the long-press.** Check the log above. The most common
  cause is missing Accessibility permission; tile4x says so on load.
- **"找不到 spacectl"** — run `./install.sh`.
- **A run was interrupted.** Reload Hammerspoon. An unfinished run is rolled
  back and its temporary desktop removed; a finished one is left alone so the
  next long-press restores it.
- **Screen Recording prompts keep appearing.** macOS has no permanent "Always
  Allow" switch; grant Hammerspoon **Full Disk Access** and restart it, or run
  `~/.hammerspoon/tile4x/spacectl screen-allow` from an app that has Full Disk
  Access. The log reports when the permission is missing.
- **Check the system support directly:** `~/.hammerspoon/tile4x/spacectl check`
  prints which APIs are available.

## Uninstall

```sh
./uninstall.sh
```

Removes the symlink, the loader block and the launch-at-login agent. If windows
are currently tiled, hold the hotkey once first so they go home before the
module disappears.

## Limitations

- **Private APIs.** `spacectl` uses SkyLight symbols and the module relies on
  Mission Control's Accessibility identifiers. A macOS update can break either;
  `spacectl check` and the on-load self-check report what is missing.
- **Verified on macOS 27.2 only.** Other versions are untested.
- **Launch at login can be switched off by macOS.** The LaunchAgent starts
  Hammerspoon when you log in; if you disable it in System Settings > General >
  Login Items & Extensions, the hotkey will not be available until you open
  Hammerspoon yourself.
- **One display.** Windows are tiled on the main screen.
- **Desktop limit.** macOS caps how many desktops a display can hold. If it
  refuses to add one, tile4x rolls back and removes the desktops it created.
- **Global settings stay where you left them only while Hammerspoon runs.** The
  Dock auto-hide and Stage Manager settings are restored from the tiled desktops
  back to your own values on every other desktop. If Hammerspoon quits or
  crashes while you are on a tiled desktop, both stay in their tiled state until
  the next start.
- **The zoom level cannot be read back.** No API reports a window's interface
  zoom, so tile4x resets and re-steps it instead of setting it, and it cannot
  check afterwards that the keystrokes landed. A window that ignored them keeps
  its old font until the next enter or leave. The same means a zoom you made by
  hand in one of the configured apps' windows is overwritten by the next enter
  or leave.

## License

MIT. See [LICENSE](LICENSE).
