-- tile4x: long-press a hotkey (Cmd+Shift+X, 2 s by default) to move the windows
-- of the configured apps into fresh, clean desktop Spaces and tile them 2x2;
-- long-press again to move them back to their original Space and restore their
-- frames. See config.example.lua for the apps, hotkey and timings.
--
-- Four windows fill one Space. More windows add Spaces: every further four get
-- their own, and a remainder of two or three gets a Space of its own. A lone
-- remainder window is the least recently used one and stays on the home Space.
--
-- Why AX (Mission Control) instead of private Space APIs: on macOS 27 the
-- private SLSBridgedSpaceCreateOperation produces a Space with no wallpaper /
-- window-wall, so WindowServer composites other Spaces' windows "through" it
-- (ghosting + black background). Driving Mission Control's "+" button over
-- Accessibility makes Dock/WindowManager perform the creation on its own
-- entitled connection, which yields a proper, clean Space with real wallpaper.
--
-- spacectl (a small ObjC helper) still does the window->Space moves, frame
-- placement is via hs.window, and the Space switching is done by pressing the
-- desktop thumbnails in Mission Control.

local M = {}

local HOME = os.getenv("HOME")

-- Directory this file was loaded from, so the module works from any checkout
-- and through the symlink install.sh creates. spacectl ships next to it.
local MODULE_DIR = (debug.getinfo(1, "S").source or ""):gsub("^@", ""):match("^(.*)/[^/]+$")
    or (HOME .. "/.hammerspoon/tile4x")

local MODULE_PARENT = MODULE_DIR:match("^(.*)/[^/]+$") or HOME
local module_paths = {
    MODULE_PARENT .. "/?.lua",
    MODULE_PARENT .. "/?/init.lua",
}
for i = #module_paths, 1, -1 do
    local candidate = module_paths[i]
    if not package.path:find(candidate, 1, true) then
        package.path = candidate .. ";" .. package.path
    end
end

local core = require("tile4x.lib.core").new(MODULE_DIR)
local store = require("tile4x.lib.store").new(core)
local windows = require("tile4x.lib.windows").new(core, store)
local layout = require("tile4x.lib.layout").new(core, store, windows)

local ctx = {
    core = core,
    store = store,
    windows = windows,
    layout = layout,
}

local fonts = require("tile4x.lib.fonts").new(ctx)
ctx.fonts = fonts
local spaces = require("tile4x.lib.spaces").new(ctx)
ctx.spaces = spaces
local zoom = require("tile4x.lib.zoom").new(ctx)
ctx.zoom = zoom
local session = require("tile4x.lib.session").new(ctx)
ctx.session = session
local hotkey = require("tile4x.lib.hotkey").new(ctx)

local state = core.state
local log = core.log
local run = core.run
local shell_quote = core.shell_quote
local SPACECTL = core.SPACECTL
local HOLD_SECONDS = core.HOLD_SECONDS
local ensure_dirs = core.ensure_dirs
local migrate_legacy = core.migrate_legacy
local tap_event = hotkey.tap_event
local cancel_hold = hotkey.cancel_hold
local combo_label = hotkey.combo_label
local HOTKEY_KEY = hotkey.HOTKEY_KEY
local HOTKEY_CODE = hotkey.HOTKEY_CODE
local on_space_change = spaces.on_space_change
local on_screen_change = layout.on_screen_change
local fullscreen_watch = fonts.fullscreen_watch
local release_in_flight_drag = zoom.release_in_flight_drag
local enter = session.enter
local leave = session.leave
local cleanup_on_start = session.cleanup_on_start

-- ---- self check -----------------------------------------------------------
--
-- Everything this module needs is verified up front, so a fresh install fails
-- with a concrete reason instead of a cryptic "Mission Control did not open"
-- in the middle of the first long-press.

local function self_check()
    local problems = {}

    local bin = io.open(SPACECTL, "r")
    if not bin then
        problems[#problems + 1] = "找不到 spacectl（" .. SPACECTL .. "），请运行 ./install.sh"
    else
        bin:close()
        local out = hs.execute(shell_quote(SPACECTL) .. " check")
        local decoded = hs.json.decode(out)
        if not decoded then
            problems[#problems + 1] = "spacectl 无法运行：" .. tostring(out)
        else
            local version = tostring(decoded.macos)
            if not decoded.core then
                problems[#problems + 1] = "macOS " .. version .. " 不支持所需的 Space API"
            end
            -- Only `move` is needed: enter() creates its Spaces with Mission
            -- Control's "+" button, never through the private create call, so
            -- a macOS build that hides that call must not block startup.
            if not decoded.move then
                problems[#problems + 1] = "macOS " .. version .. " 缺少把窗口移到 Space 的能力"
            end
        end
    end

    if not HOTKEY_CODE then
        problems[#problems + 1] = "config.lua 里的按键 '" .. tostring(HOTKEY_KEY) .. "' 不是有效的按键名"
    end

    local ax_ok, ax = pcall(hs.accessibilityState)
    if ax_ok and not ax then
        problems[#problems + 1] = "Hammerspoon 没有辅助功能权限（系统设置 > 隐私与安全性 > 辅助功能）"
    end

    return problems
end

function M.start()
    M.stop()
    ensure_dirs()
    migrate_legacy()

    local problems = self_check()
    if #problems > 0 then
        for _, p in ipairs(problems) do log("self check: %s", p) end
        hs.alert.show("tile4x:\n" .. table.concat(problems, "\n"))
        return
    end

    local st = state()
    st.armed = false
    st.x_down = false
    st.tap = hs.eventtap.new({
        hs.eventtap.event.types.keyDown,
        hs.eventtap.event.types.keyUp,
        hs.eventtap.event.types.flagsChanged,
    }, tap_event)
    st.tap:start()
    -- macOS disables an event tap whose callback ran too long, and a disabled
    -- tap makes every key press a no-op until it is restarted.
    st.tap_watchdog = hs.timer.doEvery(2, function()
        local tap = state().tap
        if tap and not tap:isEnabled() then
            tap:start()
            log("tap was disabled, restarted")
        end
    end)
    st.space_watcher = hs.spaces.watcher.new(on_space_change)
    st.space_watcher:start()
    if hs.screen and hs.screen.watcher then
        local ok, watcher = pcall(hs.screen.watcher.new, function() on_screen_change() end)
        if ok and watcher and pcall(function() watcher:start() end) then
            st.screen_watcher = watcher
        end
    end
    st.fullscreen_filter = fullscreen_watch()
    -- Quitting discards the timers of a drag in flight the same way a reload
    -- does, so the button has to be let go of here too.
    hs.shutdownCallback = release_in_flight_drag
    on_space_change()
    log("ready: hold %s for %g s", combo_label(), HOLD_SECONDS)
    -- Deferred so a reload returns immediately; the cleanup may drive
    -- Mission Control for a few seconds.
    if st.cleanup_timer then st.cleanup_timer:stop() end
    st.cleanup_timer = hs.timer.doAfter(1, function()
        state().cleanup_timer = nil
        run(cleanup_on_start)
    end)
end

function M.stop()
    release_in_flight_drag()
    cancel_hold()
    local st = state()
    st.armed = false
    st.x_down = false
    st.block_repeats = false
    st.captured = false
    st.shortcut = nil
    st.pending_key = nil
    st.zoom_key = false
    st.zoom_key_since = nil
    st.zoom_wait = nil
    st.zoom = nil
    st.synthetic_keys = nil
    st.replaying = nil
    st.zoom_seq = (st.zoom_seq or 0) + 1
    if st.zoom_timer then
        st.zoom_timer:stop()
        st.zoom_timer = nil
    end
    if st.fix_timer then
        st.fix_timer:stop()
        st.fix_timer = nil
    end
    if st.screen_refresh_timer then
        st.screen_refresh_timer:stop()
        st.screen_refresh_timer = nil
    end
    if st.screen_watcher then
        pcall(function() st.screen_watcher:stop() end)
        st.screen_watcher = nil
    end
    if st.tap_watchdog then
        st.tap_watchdog:stop()
        st.tap_watchdog = nil
    end
    if st.tap then
        st.tap:stop()
        st.tap = nil
    end
    if st.space_watcher then
        st.space_watcher:stop()
        st.space_watcher = nil
    end
    if st.fullscreen_check then
        st.fullscreen_check:stop()
        st.fullscreen_check = nil
    end
    if st.fullscreen_filter then
        pcall(function() st.fullscreen_filter:unsubscribeAll() end)
        st.fullscreen_filter = nil
    end
    st.focused_space = nil
    st.space_before_fullscreen = nil
    st.home_space = nil
    st.fullscreen_watching = nil
    st.can_measure = nil
    if st.cleanup_timer then
        st.cleanup_timer:stop()
        st.cleanup_timer = nil
    end
    -- A job that is still running when the config is replaced is abandoned
    -- here: its coroutine would otherwise keep the state of the old instance
    -- and block every later long-press. A helper process that is still going is
    -- left to finish — killing it mid-move could leave a window half way — and
    -- its callback stops at the `st.job ~= job` check.
    if st.job then
        local job = st.job
        st.job = nil
        if job.watchdog then
            job.watchdog:stop()
            job.watchdog = nil
        end
    end
    -- The helper processes outlive the module they were started by, and their
    -- callbacks write to the state of the instance that started them: they must
    -- not run into a new one.
    st.dock_want = nil
    st.stage_want = nil
    for _, key in ipairs({ "progress", "dock_task", "stage_task", "panel_task", "stage_read_task" }) do
        local task = st[key]
        st[key] = nil
        if task and task:isRunning() then task:terminate() end
    end
end

function M.enter() run(enter) end
function M.leave() run(leave) end

return M
