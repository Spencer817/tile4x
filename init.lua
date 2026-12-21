-- tile4x: long-press a hotkey (Cmd+Shift+X, 2 s by default) to move the windows
-- of the configured apps into fresh, clean desktop Spaces and tile them 2x2;
-- long-press again to move them back to their original Space and restore their
-- frames. See config.example.lua for the apps, hotkey and timings.
--
-- Four windows fill one Space. More windows add Spaces: every further four get
-- their own, and a remainder of two or three gets a Space of its own. A lone
-- remainder window is the least recently used one and stays on the home Space.
--
-- While a finished tiling is active, opening a new window of a configured app
-- adopts it automatically after a short debounce: it joins the first tiled
-- Space that still has room (3 -> 4 puts it below the full-height left window,
-- bottom-left), or (when all Spaces are full) promotes the kept window and
-- itself into a new Space, or becomes the new kept window on the home Space.
-- Closing a tiled window reflows only its Space (4 -> 3 stretches the left
-- window full-height again); closing the last window of a Space deletes that
-- Space. Multiple new windows are processed in order, and the final view
-- switches to the Space the last new window ended up on. The state recorded for
-- the session is extended before anything moves, so the next long-press still
-- restores every window's original Space, frame and font.
--
-- Why AX (Mission Control) instead of private Space APIs: on macOS 27 the
-- private SLSBridgedSpaceCreateOperation produces a Space with no wallpaper /
-- window-wall, so WindowServer composites other Spaces' windows "through" it
-- (ghosting + black background). Driving Mission Control's "+" button over
-- Accessibility makes Dock/WindowManager perform the creation on its own
-- entitled connection, which yields a proper, clean Space with real wallpaper.
--
-- spacectl (a small ObjC helper) still does the window->Space moves, frame
-- placement is via hs.window. Switching to a Space that already exists uses
-- spacectl's instant focus; only creating a Space (and entering its thumbnail)
-- goes through Mission Control's AX interface.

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
local screenrec = require("tile4x.lib.screenrec").new(ctx)
ctx.screenrec = screenrec
local session = require("tile4x.lib.session").new(ctx)
ctx.session = session
local hotkey = require("tile4x.lib.hotkey").new(ctx)

local state = core.state
local log = core.log
local run = core.run
local APP_BUNDLES = core.APP_BUNDLES
local read_state = store.read_state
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
local adopt_new_windows = session.adopt_new_windows
local close_windows = session.close_windows
local cleanup_on_start = session.cleanup_on_start
local start_screenrec = screenrec.start
local stop_screenrec = screenrec.stop

-- ---- automatic adoption and close reflow ----------------------------------
--
-- Once a tiling has finished, newly opened windows of the configured apps are
-- collected for a second and handed to session.adopt_new_windows(). Events that
-- arrive while an operation is running are held until it finishes. Closed
-- tracked windows are collected briefly and handed to session.close_windows() so
-- their Space reflows (and an emptied Space is removed).

local ADOPT_DEBOUNCE = 1.0
local CLOSE_DEBOUNCE = 0.4

local function window_bundle(w)
    local ok, app = pcall(function() return w:application() end)
    if not ok or not app then return nil end
    local okBundle, bundle = pcall(function() return app:bundleID() end)
    if okBundle then return bundle end
    return nil
end

local function is_target_bundle(bundle)
    if not bundle then return false end
    for _, b in ipairs(APP_BUNDLES) do
        if b == bundle then return true end
    end
    return false
end

local function window_known(saved, id)
    for _, e in ipairs(saved.windows or {}) do
        if e.id == id then return true end
    end
    local kept = saved.kept
    return type(kept) == "table" and kept.id == id
end

local adopt_flush
local function schedule_adopt_flush(delay)
    local st = state()
    if st.adopt_timer then st.adopt_timer:stop() end
    st.adopt_timer = hs.timer.doAfter(delay or ADOPT_DEBOUNCE, function()
        local s = state()
        s.adopt_timer = nil
        adopt_flush()
    end)
end

local function on_target_window_event(w)
    local st = state()
    if st.job or not w then return end
    local ok, id = pcall(function() return w:id() end)
    if not ok or not id then return end
    if not is_target_bundle(window_bundle(w)) then return end
    local saved = read_state()
    if not saved or saved.pending or window_known(saved, id) then return end
    st.adopt_candidates = st.adopt_candidates or {}
    st.adopt_candidates[id] = true
    schedule_adopt_flush()
end

adopt_flush = function()
    local st = state()
    local pending = st.adopt_candidates
    if not pending or next(pending) == nil then
        st.adopt_candidates = nil
        return
    end
    if st.job then
        schedule_adopt_flush(0.3)
        return
    end
    local saved = read_state()
    if not saved or saved.pending then
        st.adopt_candidates = nil
        return
    end
    local ids = {}
    for id in pairs(pending) do
        if not window_known(saved, id) then ids[#ids + 1] = id end
    end
    st.adopt_candidates = nil
    if #ids == 0 then return end
    table.sort(ids)
    log("adopt: %d new window(s) detected", #ids)
    run(function() adopt_new_windows(ids) end)
end

local close_flush
local function schedule_close_flush(delay)
    local st = state()
    if st.close_timer then st.close_timer:stop() end
    st.close_timer = hs.timer.doAfter(delay or CLOSE_DEBOUNCE, function()
        local s = state()
        s.close_timer = nil
        close_flush()
    end)
end

local function on_target_window_destroyed(w)
    if not w then return end
    local ok, id = pcall(function() return w:id() end)
    if not ok or not id then return end
    local st = state()
    st.close_candidates = st.close_candidates or {}
    st.close_seen = st.close_seen or {}
    if st.close_seen[id] then return end
    st.close_seen[id] = true
    st.close_candidates[#st.close_candidates + 1] = id
    schedule_close_flush()
end

close_flush = function()
    local st = state()
    local pending = st.close_candidates
    if not pending or #pending == 0 then
        st.close_candidates = nil
        st.close_seen = nil
        return
    end
    if st.job then
        schedule_close_flush(0.3)
        return
    end
    local saved = read_state()
    if not saved or saved.pending then
        st.close_candidates = nil
        st.close_seen = nil
        return
    end
    local ids = {}
    for _, id in ipairs(pending) do
        if window_known(saved, id) then ids[#ids + 1] = id end
    end
    st.close_candidates = nil
    st.close_seen = nil
    if #ids == 0 then return end
    log("close: %d tracked window(s) destroyed", #ids)
    run(function() close_windows(ids) end)
end

local function new_window_watch()
    -- hammerspoon only registers the windows of the current Space when a filter
    -- starts (and remembers visited Spaces); windows already on another tiled
    -- Space would get no windowDestroyed event when closed. Refresh on every
    -- Space change so each Space's windows are registered when it is shown.
    pcall(function() hs.window.filter.forceRefreshOnSpaceChange = true end)
    -- hs.window.filter matches app names, not bundle IDs, so the filter lets
    -- visible windows of any app through (including non-standard windows) and
    -- on_target_window_event() keeps only the configured bundles.
    local ok, filter = pcall(hs.window.filter.new, true)
    if not ok or not filter then
        log("adopt: window filter unavailable (%s)", tostring(filter))
        return nil
    end
    pcall(function()
        filter:setOverrideFilter({ visible = true, allowRoles = "*" })
    end)
    -- Hammerspoon's filter event for a window that becomes visible (including
    -- one just created) is windowVisible; there is no windowShown event.
    for _, event in ipairs({ "windowCreated", "windowVisible" }) do
        local okSub, err = pcall(function()
            filter:subscribe(event, on_target_window_event)
        end)
        if not okSub then
            log("adopt: cannot subscribe %s (%s)", tostring(event), tostring(err))
        end
    end
    -- A filter restricted to visible windows does not emit windowDestroyed for
    -- a window that was minimized or hidden first, so closing uses its own
    -- unfiltered watcher and lets on_target_window_destroyed() match saved ids.
    local close_filter = nil
    local okCloseFilter, cf = pcall(hs.window.filter.new, true)
    if okCloseFilter and cf then
        close_filter = cf
        local okDestroy, destroyErr = pcall(function()
            close_filter:subscribe("windowDestroyed", on_target_window_destroyed)
        end)
        if not okDestroy then
            log("close: cannot subscribe windowDestroyed (%s)", tostring(destroyErr))
        else
            log("close: watching windowDestroyed")
        end
    else
        log("close: window filter unavailable (%s)", tostring(cf))
    end
    return filter, close_filter
end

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
    st.adopt_candidates = nil
    st.close_candidates = nil
    st.close_seen = nil
    st.adopt_filter, st.close_filter = new_window_watch()
    -- Quitting discards the timers of a drag in flight the same way a reload
    -- does, so the button has to be let go of here too.
    hs.shutdownCallback = release_in_flight_drag
    on_space_change()
    start_screenrec()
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
    stop_screenrec()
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
    if st.adopt_timer then
        st.adopt_timer:stop()
        st.adopt_timer = nil
    end
    if st.close_timer then
        st.close_timer:stop()
        st.close_timer = nil
    end
    for _, key in ipairs({ "adopt_filter", "close_filter" }) do
        local filter = st[key]
        st[key] = nil
        if filter then
            pcall(function() filter:unsubscribeAll() end)
            pcall(function() if filter.delete then filter:delete() end end)
        end
    end
    st.adopt_candidates = nil
    st.close_candidates = nil
    st.close_seen = nil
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
