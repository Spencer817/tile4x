# tile4x

[English](README.md) | [简体中文](README.zh-CN.md)

Hold `Cmd+Shift+X` for 1.5 seconds and windows from your configured apps move to fresh desktops and snap into a grid.

Hold it again and they return to their original desktops, positions and font sizes.

tile4x is a [Hammerspoon](https://www.hammerspoon.io) module with two Objective-C helpers: `spacectl` moves windows between Spaces and `countdown` shows the hold timer.

## Demo

https://github.com/user-attachments/assets/5971c7e9-9096-4b8b-985e-eebb71216728

[Download the 39-second launch video](media/tile4x-launch.mp4?raw=1) (1080p, 60 fps, with sound).

## Core features

- **Tile windows**: Hold `Cmd+Shift+X` for 1.5 seconds to move configured apps' windows to new desktops and tile them in a 2×2 grid.

- **Automatic pagination**: Up to four windows fill one desktop; extra windows create more desktops.

- **Leave the remainder behind**: A single leftover window stays on the home desktop; two or three get a dedicated desktop.

- **Restore everything**: Hold the hotkey again to restore every window to its original desktop, frame and font, and delete temporary desktops.

- **Adopt new windows**: New windows opened while tiled are picked up automatically and fitted into the layout.

- **Reflow on close**: Closing a tiled window makes the remaining windows fill the desktop again.

- **Hover zoom**: On a tiled desktop, point at a window and press `Option+X` to fill the tiled area at default zoom; press again to restore it.

- **Keep Cursor layout**: Zoom keeps the editor and Agent chat divider at the same share when Screen Recording is granted.

- **Consistent font sizes**: Tiled windows use `tile_zoom_level` (default `-2`) and return to `home_zoom_level` (default `0`) when they leave.

- **Remember layout**: tile4x remembers the leftover window and window slots across app restarts.

## Requirements

- macOS (verified on **27.2** only)

- [Hammerspoon](https://www.hammerspoon.io) (`brew install --cask hammerspoon`)

- Xcode Command Line Tools (`xcode-select --install`)

## Install

```sh
git clone https://github.com/Spencer817/tile4x.git
cd tile4x
./install.sh
```

The installer builds the helpers, runs the `spacectl` self-check, symlinks the checkout to `~/.hammerspoon/tile4x`, adds the loader to `~/.hammerspoon/init.lua` and installs a login LaunchAgent.

Then grant permissions in System Settings → Privacy & Security:

- **Accessibility**: enable Hammerspoon (required).

- **Screen Recording**: optional, used to keep the Cursor chat pane ratio during zoom.

- **Full Disk Access**: optional, reduces repeated Screen Recording prompts on macOS 27.2.

Restart Hammerspoon after granting permissions.

Re-run `./install.sh` after pulling updates.

## Configuration

```sh
cp config.example.lua config.lua
```

`config.lua` is ignored by git, and every key is optional:

- `apps`: bundle IDs to tile, default `{ "com.todesktop.230313mzl4w4u92" }` (Cursor).

- `hold_seconds`: required hold time, default `1.5` seconds.

- `gap`: gap between tiled windows in points, default `4`.

- `hotkey`: tiling hotkey, default `Cmd+Shift+X`.

- `zoom_hotkey`: hover zoom hotkey, default `Option+X`.

- `tile_zoom_level`: interface zoom while tiled, default `-2`.

- `home_zoom_level`: interface zoom after leaving tiled desktops, default `0`.

Reload Hammerspoon after editing `config.lua`.

## Troubleshooting

- The long-press does nothing: check Accessibility permission and the log at `~/Library/Logs/tile4x/tile4x.log`.

- `spacectl` not found: run `./install.sh` again.

- Screen Recording prompts keep appearing: grant Hammerspoon Full Disk Access and restart it, or run `~/.hammerspoon/tile4x/spacectl screen-allow`.

- Check system support: run `~/.hammerspoon/tile4x/spacectl check`.

Reload Hammerspoon after an interrupted run to roll back unfinished state.

## Uninstall

```sh
./uninstall.sh
```

If windows are still tiled, hold the hotkey once to restore them first.

## Limitations

- Uses private APIs and Mission Control Accessibility identifiers that a macOS update can break.

- Verified on macOS 27.2 only; other versions are untested.

- Tiles windows on the main display only.

- macOS limits the number of desktops; tile4x rolls back if one cannot be created.

- The current zoom level cannot be read back, so manual zoom changes are overwritten on the next enter or leave.

- Dock auto-hide and Stage Manager are restored only while Hammerspoon is running.

## License

MIT. See [LICENSE](LICENSE).
