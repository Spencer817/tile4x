local M = {}

function M.new(ctx)
    local core = ctx.core
    local store = ctx.store
    local layout = ctx.layout
    local state = core.state
    local log = core.log
    local sleep_ms = core.sleep_ms
    local read_state = store.read_state
    local tile_frame_of = store.tile_frame_of
    local frames_equal = layout.frames_equal
    local TILE_ZOOM_LEVEL = core.TILE_ZOOM_LEVEL
    local HOME_ZOOM_LEVEL = core.HOME_ZOOM_LEVEL

    local set_zoom_level, fullscreen_now, forget_font

    -- ---- fullscreen windows ----------------------------------------------------
    --
    -- A Cursor window can go fullscreen on a tiled desktop (Ctrl+Cmd+F, the green
    -- button, or macOS taking the zoom for itself). That splits the window onto a
    -- fullscreen Space, where every keystroke, the zoom shortcuts included, goes to
    -- the window's editor instead of reaching the zoom, and the focus cannot reach
    -- the window either. It is left at whatever font its last manual zoom set,
    -- while its neighbours stay at tile_zoom_level. On the way back the same
    -- happens: the last stroke can be lost in the closing animation.
    --
    -- A window therefore keeps whatever font it had while it is fullscreen, and is
    -- put at the level its Space asks for once it leaves. Leaving is caught by the
    -- window filter's unfullscreened event and, because that event is driven by
    -- move notifications an Electron window may not send, by the Space watcher as
    -- a fallback: the fullscreen Space is left for the Space that was focused
    -- before it, which is recorded here.
    --
    -- The frame is corrected the same way: macOS often hands a window out of
    -- fullscreen a frame of its own, so a tiled window is put back on its tile.

    -- The level a Space asks for: the tile font on a tiled Space, the home font
    -- everywhere else.
    local function level_for_space(sid)
        local saved = read_state()
        for _, s in ipairs(saved and saved.spaces or {}) do
            if s == sid then return TILE_ZOOM_LEVEL, true end
        end
        return HOME_ZOOM_LEVEL, false
    end

    -- Bounded polling without a coroutine: `fn` is asked every 40 ms until it
    -- returns something other than nil, or `tries` runs out.
    local function poll_until(tries, fn)
        local function step(left)
            local v = fn()
            if v ~= nil or left <= 0 then return v end
            hs.timer.doAfter(0.04, function() step(left - 1) end)
        end
        return step(tries)
    end

    -- The focused window, or nil when `id` is given and a different window has it.
    local function window_focused(id)
        local ok, fw = pcall(hs.window.focusedWindow)
        if not ok then return nil end
        if not id then return fw end
        local ok2, fid = pcall(function() return fw and fw:id() end)
        if ok2 and fid == id then return fw end
        return nil
    end

    -- Filter callbacks run outside the job machinery; a long callback must not
    -- touch the keyboard while a tiling job owns it, or while a divider drag holds
    -- the pointer. Set from the shortcuts' departure until the window is placed.
    local function fullscreen_watching(on)
        local st = state()
        st.fullscreen_watching = on or nil
    end

    -- Put one window at `level` and back on its tile, without a coroutine: focus
    -- it, wait for the focus, send the shortcuts, then the frame a moment later.
    -- The keystrokes only reach the app's frontmost window, so a window that never
    -- takes the focus is left alone rather than zoomed with strokes meant for its
    -- neighbour, and the window that had the focus gets it back at the end.
    --
    -- The window is raised only on screen: bringing a hidden app forward would
    -- take the user away from what they were doing.
    local function app_is_hidden(w)
        local ok, app = pcall(function() return w:application() end)
        if not ok or not app then return false end
        local okVis, vis = pcall(function() return app:isHidden() end)
        return okVis and vis == true
    end

    local function step_window_font(w, id, level)
        local st = state()
        if st.job or st.hold_timer then
            log("fullscreen: window %d left fullscreen during a job, left to it", id)
            return
        end
        if st.drag then
            -- A divider drag owns the focus and the pointer: the window is stepped
            -- once the drag has been let go.
            hs.timer.doAfter(0.6, function() step_window_font(w, id, level) end)
            return
        end
        if fullscreen_now(w) then
            log("fullscreen: window %d is fullscreen again, left as it is", id)
            return
        end
        local front = window_focused(nil)
        forget_font(id)
        local hidden = app_is_hidden(w)
        if not hidden then pcall(function() w:focus() end) end
        if not hidden then
            poll_until(60, function()
                if state().job then return false end
                if window_focused(id) then return true end
                if fullscreen_now(w) then return false end
                pcall(function() w:focus() end)
                return nil
            end)
        end
        local done = function()
            if front and not fullscreen_now(front) then pcall(function() front:focus() end) end
        end
        if not window_focused(id) or state().job then
            log("fullscreen: window %d did not take the focus, left as it is", id)
            return done()
        end
        fullscreen_watching(true)
        set_zoom_level(w, level, function(ok)
            if ok then
                st.font = st.font or {}
                st.font[id] = level
                log("fullscreen: window %d back at %+d", id, level)
            else
                log("fullscreen: window %d did not take the zoom keys", id)
            end
        end)
        local tile = nil
        if select(2, level_for_space(ctx.spaces.currentSpace())) then tile = tile_frame_of(id) end
        if tile and not (st.zoom and st.zoom.id == id) then
            hs.timer.doAfter(0.5, function()
                fullscreen_watching(false)
                if state().job or fullscreen_now(w) then return done() end
                local ok, f = pcall(function() return w:frame() end)
                if ok and f and not frames_equal(f, tile, 2) then
                    pcall(function() w:setFrame(hs.geometry.rect(tile.x, tile.y, tile.w, tile.h), 0) end)
                    log("fullscreen: window %d back on its tile", id)
                end
                done()
            end)
        else
            hs.timer.doAfter(0.1, function()
                fullscreen_watching(false)
                done()
            end)
        end
    end

    local function on_window_unfullscreened(w)
        local okid, id = pcall(function() return w and w:id() end)
        if not okid or not id then return end
        log("fullscreen: window %d left fullscreen", id)
        -- The exit animation comes first: until it is over the window still reads
        -- as fullscreen, and the Space it is on is still the fullscreen one.
        poll_until(40, function()
            if state().job then return false end
            return (not fullscreen_now(w)) or nil
        end)
        hs.timer.doAfter(0.4, function()
            state().fullscreen_watching = nil
            local sid = state().space_before_fullscreen
            local ok, spaces = pcall(hs.spaces.windowSpaces, id)
            if ok and type(spaces) == "table" and spaces[1] and spaces[1] ~= sid then
                -- The window really is on a normal Space now, so that one decides.
                local _, tiled = level_for_space(spaces[1])
                if tiled or spaces[1] == state().home_space then sid = spaces[1] end
            end
            step_window_font(w, id, (level_for_space(sid)))
        end)
    end

    -- A window went fullscreen: the font it is at is no longer tile4x's to know,
    -- and a zoom record for it is stale.
    local function on_window_fullscreened(w)
        local okid, id = pcall(function() return w and w:id() end)
        if not okid or not id then return end
        forget_font(id)
        fullscreen_watching(true)
        log("fullscreen: window %d went fullscreen", id)
    end

    -- Fullscreen events only name the window; step_window_font() decides whether it
    -- is one of the tiled app's. The default filter excludes fullscreen windows, so
    -- the override has to let them back in, and the pair of events it registers is
    -- the cheap way to be told about a window without watching every move.
    local function fullscreen_watch()
        local ok, filter = pcall(hs.window.filter.new)
        if not ok or not filter then
            log("fullscreen: window filter unavailable (%s)", tostring(filter))
            return nil
        end
        pcall(function()
            filter:setOverrideFilter({ fullscreen = true, visible = true, allowRoles = "*" })
        end)
        filter:subscribe(hs.window.filter.windowFullscreened, function(w) on_window_fullscreened(w) end)
        filter:subscribe(hs.window.filter.windowUnfullscreened, function(w) on_window_unfullscreened(w) end)
        return filter
    end

    -- Leave `fs` (windows recorded in the tiling that turned up fullscreen) before
    -- the rest of the desktop is put back under them: a window that stays
    -- fullscreen hides its Space, and the keystrokes meant for it land in its
    -- editor. An exit the user has already started is waited for, not repeated;
    -- one that does not begin is taken by tile4x. Runs inside the job coroutine.
    local function unfullscreen_wait(fs)
        for _, v in ipairs(fs) do
            for _ = 1, 6 do
                if not fullscreen_now(v.handle) then break end
                sleep_ms(100)
            end
            if fullscreen_now(v.handle) then
                pcall(function() v.handle:setFullScreen(false) end)
                log("fullscreen: window %d taken out of fullscreen to restore it", v.id)
                for _ = 1, 60 do
                    if not fullscreen_now(v.handle) then break end
                    sleep_ms(100)
                end
                if fullscreen_now(v.handle) then
                    log("fullscreen: window %d would not leave fullscreen", v.id)
                else
                    sleep_ms(450)
                end
            end
        end
    end

    -- The recorded windows of the tiling that are fullscreen right now. A
    -- fullscreen window has moved off its tiled Space onto a fullscreen Space of
    -- its own, so it cannot be found by looking at the Spaces in the state: the
    -- recorded ids and the live handles are what name it.
    local function fullscreen_targets(entries, handles)
        local out, seen = {}, {}
        for _, e in ipairs(entries or {}) do
            local w = handles and handles[e.id]
            if w and not seen[e.id] and fullscreen_now(w) then
                seen[e.id] = true
                out[#out + 1] = { id = e.id, handle = w }
            end
        end
        return out
    end

    -- Cursor keeps its UI zoom per window and exposes no way to set it, so the
    -- built-in shortcuts are the only handle on it: Cmd+Numpad0 back to the
    -- default, then Cmd+- / Cmd+= to step. Resetting first makes the result
    -- independent of the level the window happened to have.
    local KEYMAP = hs.keycodes and hs.keycodes.map or {}
    local ZOOM_RESET_KEY = KEYMAP.pad0 or 82
    local ZOOM_OUT_KEY = KEYMAP["-"] or 27
    local ZOOM_IN_KEY = KEYMAP["="] or 24

    -- The keystrokes that take a window from any level to `level`.
    local function zoom_keys(level)
        local keys = { ZOOM_RESET_KEY }
        local key = level < 0 and ZOOM_OUT_KEY or ZOOM_IN_KEY
        for _ = 1, math.floor(math.abs(level) + 0.5) do keys[#keys + 1] = key end
        return keys
    end

    -- Electron drops shortcut keystrokes that arrive in the same run-loop turn,
    -- so the strokes of one reset-and-step sequence are spaced out. Every
    -- sequence goes through one queue so two requests close together cannot
    -- interleave their keys and leave a window at a level neither asked for.
    local ZOOM_KEY_GAP = 0.03
    local ZOOM_KEY_TAIL = 0.2

    -- The keystrokes go to the window's own application, so a focus change in
    -- between cannot send them elsewhere. They still come back through our tap:
    -- while they are in flight the tap must let them through untouched instead of
    -- reading them as user input.
    local function post_zoom_key(app, code)
        hs.eventtap.event.newKeyEvent({ "cmd" }, code, true):post(app)
        hs.eventtap.event.newKeyEvent({ "cmd" }, code, false):post(app)
    end

    local function focused_id()
        local ok, fw = pcall(hs.window.focusedWindow)
        if not ok or not fw then return nil end
        local ok2, id = pcall(function() return fw:id() end)
        return ok2 and id or nil
    end

    local key_queue = {}
    local key_pump = nil
    local pumping = false

    local function release_synthetic_keys()
        hs.timer.doAfter(ZOOM_KEY_TAIL, function()
            local s = state()
            s.synthetic_keys = math.max(0, (s.synthetic_keys or 1) - 1)
        end)
    end

    local function pump_zoom_keys()
        key_pump = nil
        local job = key_queue[1]
        if not job then return end
        local delivered = true
        if job.id and focused_id() ~= job.id then
            delivered = false
        else
            local code = job.keys[job.next]
            job.next = job.next + 1
            post_zoom_key(job.app, code)
        end
        if not delivered or job.next > #job.keys then
            table.remove(key_queue, 1)
            release_synthetic_keys()
            if not delivered then
                log("font: window %d lost the focus, zoom keys stopped", job.id)
            end
            if job.done then
                local done = job.done
                job.done = nil
                pumping = true
                local ok, err = pcall(done, delivered)
                pumping = false
                if not ok then log("font: zoom callback failed (%s)", tostring(err)) end
            end
        end
        if #key_queue > 0 and not key_pump then
            key_pump = hs.timer.doAfter(ZOOM_KEY_GAP, pump_zoom_keys)
        end
    end

    function set_zoom_level(w, level, done)
        local ok, app = pcall(function() return w:application() end)
        local okId, id = pcall(function() return w:id() end)
        if not ok or not app or not okId or not id then return false end
        local st = state()
        st.synthetic_keys = (st.synthetic_keys or 0) + 1
        key_queue[#key_queue + 1] = { app = app, id = id, keys = zoom_keys(level),
            next = 1, done = done }
        if not key_pump and not pumping then
            key_pump = hs.timer.doAfter(0, pump_zoom_keys)
        end
        return true
    end

    -- A fullscreen window ignores the zoom shortcuts, and while it is fullscreen
    -- the focus cannot reach it either. Its zoom is therefore whatever the user
    -- last set by hand, so the record is dropped: the next step resets the window
    -- first and lands where asked no matter where it started.
    function fullscreen_now(w)
        local ok, fs = pcall(function() return w:isFullScreen() end)
        return ok and fs == true
    end

    function forget_font(id)
        local st = state()
        if id and st.font then st.font[id] = nil end
    end

    -- Waits for the queued zoom keys of one already-focused window. Runs inside
    -- the job coroutine, so sleeping here does not block the key pump.
    local function zoom_window(w, id, level)
        local finished, delivered = false, false
        if not set_zoom_level(w, level, function(ok)
            finished = true
            delivered = ok == true
        end) then
            return false
        end
        local waited = 0
        while not finished and waited < 1500 do
            sleep_ms(10)
            waited = waited + 10
        end
        if not finished then
            log("font: window %d zoom keys did not complete", id)
            return false
        end
        return delivered
    end

    -- Runs inside the job coroutine. Puts every window in `ids` at `level`, one at
    -- a time: Cursor's zoom is per window and only the app's frontmost window
    -- receives the shortcuts, so each window is raised and waited for. A window
    -- that never takes the focus is left alone rather than zoomed by a keystroke
    -- meant for its neighbour, and the window that was frontmost comes back at the
    -- end. The strokes are spaced out by set_zoom_level() because Electron drops
    -- keys that arrive in the same run-loop turn.
    --
    -- This is what keeps the tiled desktop uniform: hover zoom only ever touches
    -- the one window it was aimed at, so without it a window that was zoomed once
    -- (or never) would keep a different font than its neighbours for the rest of
    -- the session.
    local function normalize_fonts(handles, ids, level)
        if #ids == 0 then return 0 end
        local st = state()
        local front
        do
            local ok, fw = pcall(hs.window.focusedWindow)
            if ok then front = fw end
        end
        local done = 0
        for _, id in ipairs(ids) do
            local w = handles[id]
            if not w then
                log("font: window %d is gone, skipped", id)
            else
                -- A fullscreen window turns every keystroke into a no-op, and the
                -- focus never reaches it: it is left to the fullscreen watcher,
                -- which catches the window on the way out.
                if fullscreen_now(w) then
                    log("font: window %d is fullscreen, left to the fullscreen watcher", id)
                else
                    pcall(function() w:focus() end)
                    local focused = false
                    for _ = 1, 30 do
                        local ok, fw = pcall(hs.window.focusedWindow)
                        local ok2, fid = pcall(function() return fw and fw:id() end)
                        if ok and ok2 and fid == id then focused = true break end
                        sleep_ms(20)
                    end
                    if not focused then
                        log("font: window %d did not take the focus, left as it is", id)
                    else
                        if zoom_window(w, id, level) then
                            st.font = st.font or {}
                            st.font[id] = level
                            done = done + 1
                        else
                            log("font: window %d did not take the zoom keys", id)
                        end
                        sleep_ms(40)
                    end
                end
            end
        end
        if front then pcall(function() front:focus() end) end
        log("font: %d of %d window(s) at %+d", done, #ids, level)
        return done
    end

    return {
        level_for_space = level_for_space,
        poll_until = poll_until,
        step_window_font = step_window_font,
        fullscreen_watching = fullscreen_watching,
        fullscreen_watch = fullscreen_watch,
        unfullscreen_wait = unfullscreen_wait,
        fullscreen_targets = fullscreen_targets,
        normalize_fonts = normalize_fonts,
        set_zoom_level = set_zoom_level,
        fullscreen_now = fullscreen_now,
        forget_font = forget_font,
        ZOOM_RESET_KEY = ZOOM_RESET_KEY,
        ZOOM_OUT_KEY = ZOOM_OUT_KEY,
        ZOOM_IN_KEY = ZOOM_IN_KEY,
    }
end

return M
