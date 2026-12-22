# tile4x

[English](README.md) | [简体中文](README.zh-CN.md)

按住 `Cmd+Shift+X` 1.5 秒，配置应用的窗口会移动到全新的桌面并自动平铺成网格。

再按一次，窗口会回到原来的桌面、位置和字号。

tile4x 是一个 [Hammerspoon](https://www.hammerspoon.io) 模块，包含两个 Objective-C 辅助工具：`spacectl` 用于跨 Space 移动窗口，`countdown` 用于显示按住计时。

## 演示视频

https://github.com/user-attachments/assets/5971c7e9-9096-4b8b-985e-eebb71216728

[下载 39 秒演示视频](media/tile4x-launch.mp4?raw=1)（1080p，60fps，带声音）。

## 核心功能

- **一键平铺**：按住 `Cmd+Shift+X` 1.5 秒，配置应用的窗口会移动到新桌面并按 2×2 网格平铺。

- **自动分页**：每 4 个窗口占一个桌面，多出的窗口会继续创建新桌面。

- **余数窗口处理**：只剩 1 个窗口时留在原桌面；剩 2 个或 3 个时会单独组成一个桌面。

- **一键还原**：再次按住快捷键，所有窗口回到原桌面、原位置和原字号，临时桌面会被删除。

- **自动接管新窗口**：平铺期间新打开的窗口会自动加入布局。

- **关闭自动重排**：关闭平铺窗口后，剩余窗口会自动填满桌面。

- **悬停放大**：在平铺桌面将鼠标指向窗口并按 `Option+X`，窗口会铺满整个平铺区域并恢复默认字号；再按一次还原。

- **保持 Cursor 布局**：授予屏幕录制权限后，放大时会让编辑器和 Agent 聊天框保持原来的分割比例。

- **统一字号**：进入平铺时使用 `tile_zoom_level`（默认 `-2`），退出时恢复 `home_zoom_level`（默认 `0`）。

- **记忆布局**：记住上次留下的窗口和窗口位置，应用重启后仍尽量保持一致。

## 环境要求

- macOS（仅在 **27.2** 验证）

- [Hammerspoon](https://www.hammerspoon.io)（`brew install --cask hammerspoon`）

- Xcode Command Line Tools（`xcode-select --install`）

## 安装

```sh
git clone https://github.com/Spencer817/tile4x.git
cd tile4x
./install.sh
```

安装脚本会编译辅助工具、执行 `spacectl` 自检、创建 `~/.hammerspoon/tile4x` 软链接、向 `~/.hammerspoon/init.lua` 添加加载配置，并安装登录启动项。

然后在「系统设置 → 隐私与安全性」中授权：

- **辅助功能**：开启 Hammerspoon（必需）。

- **屏幕录制**：可选，用于放大时保持 Cursor 聊天框比例。

- **完全磁盘访问权限**：可选，用于减少 macOS 27.2 反复弹出的屏幕录制授权提示。

授权后重启 Hammerspoon。

拉取更新后重新运行 `./install.sh`。

## 配置

```sh
cp config.example.lua config.lua
```

`config.lua` 已被 git 忽略，所有配置项都是可选的：

- `apps`：需要平铺的应用 Bundle ID，默认 `{ "com.todesktop.230313mzl4w4u92" }`（Cursor）。

- `hold_seconds`：需要按住快捷键的时间，默认 `1.5` 秒。

- `gap`：平铺窗口之间的间距，默认 `4` 点。

- `hotkey`：平铺快捷键，默认 `Cmd+Shift+X`。

- `zoom_hotkey`：悬停放大快捷键，默认 `Option+X`。

- `tile_zoom_level`：平铺时的界面缩放级别，默认 `-2`。

- `home_zoom_level`：退出平铺后恢复的界面缩放级别，默认 `0`。

修改 `config.lua` 后重载 Hammerspoon 生效。

## 常见问题

- 长按没有反应：检查辅助功能权限，并查看日志 `~/Library/Logs/tile4x/tile4x.log`。

- 提示找不到 `spacectl`：重新运行 `./install.sh`。

- 屏幕录制授权提示反复出现：给 Hammerspoon 开启完全磁盘访问权限并重启，或运行 `~/.hammerspoon/tile4x/spacectl screen-allow`。

- 检查系统支持：运行 `~/.hammerspoon/tile4x/spacectl check`。

如果一次平铺或还原被中断，重载 Hammerspoon 即可回滚未完成的状态。

## 卸载

```sh
./uninstall.sh
```

卸载前如果窗口仍处于平铺状态，先按住快捷键还原一次。

## 限制

- 依赖私有 API 和 macOS 辅助功能标识，macOS 更新可能导致失效。

- 仅在 macOS 27.2 验证，其他版本未测试。

- 只在主屏幕平铺窗口。

- macOS 对桌面数量有限制，无法创建新桌面时会自动回滚。

- 无法读取窗口当前缩放级别，因此手动调整的字号会在下次进入或退出平铺时被覆盖。

- Dock 自动隐藏和台前调度只会在 Hammerspoon 运行期间随桌面切换恢复。

## 许可证

MIT，详见 [LICENSE](LICENSE)。
