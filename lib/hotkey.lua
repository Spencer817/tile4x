local M = {}

function M.new(ctx)
    local core = ctx.core
    local store = ctx.store
    local fonts = ctx.fonts
    local zoom = ctx.zoom
    local session = ctx.session
    local state = core.state
    local log = core.log
    local sleep_ms = core.sleep_ms
    local run = core.run
    local HOLD_SECONDS = core.HOLD_SECONDS
    local APP_BUNDLES = core.APP_BUNDLES
    local HOTKEY = core.HOTKEY
    local ZOOM = core.ZOOM
    local DEFAULTS = core.DEFAULTS
    local COUNTDOWN = core.COUNTDOWN
    local read_state = store.read_state
    local ZOOM_RESET_KEY = fonts.ZOOM_RESET_KEY
    local ZOOM_OUT_KEY = fonts.ZOOM_OUT_KEY
    local ZOOM_IN_KEY = fonts.ZOOM_IN_KEY
    local tiled_space = zoom.tiled_space
    local start_zoom = zoom.start_zoom
    local replay_zoom_key = zoom.replay_zoom_key
    local session_is_live = session.session_is_live
    local drop_stale_session = session.drop_stale_session
    local leave = session.leave
    local enter = session.enter

    -- ---- progress ring --------------------------------------------------------

    -- The ring's process lives in the global state, like the tap: a reload must be
    -- able to take down the ring of the previous instance, which a module local
    -- would lose.
    local function progress_task()
        return state().progress
    end

    local function hide_progress()
        local task = progress_task()
        state().progress = nil
        if task and task:isRunning() then task:terminate() end
    end

    local function show_progress(deadline)
        hide_progress()
        local task
        task = hs.task.new(COUNTDOWN, function(code, _, err)
            -- A cancelled preview can exit after the next key-down.
            if state().progress ~= task then return end
            state().progress = nil
            if code ~= 0 then log("countdown failed (%s): %s", code, err) end
        end, { tostring(HOLD_SECONDS), tostring(deadline) })
        if task and task:start() then
            state().progress = task
        else
            log("cannot start countdown; re-run ./install.sh")
        end
    end

    -- ---- hotkey ---------------------------------------------------------------
    --
    -- Modifiers may arrive after X. In target apps keep the first down pending
    -- until the chord forms, or a release, repeat or another key confirms typing.

    -- The tap and its bookkeeping live in a global so a config reload can always
    -- dispose of the previous tap. Keeping them in module locals leaks the old tap
    -- on every reload (package.loaded already holds the module, so M.stop() runs
    -- against a fresh table with no reference to the running tap), and two live
    -- taps fire the hold twice — which created two Spaces per long-press.
    local HOTKEY_MODS = type(HOTKEY.mods) == "table" and HOTKEY.mods or DEFAULTS.hotkey.mods
    local HOTKEY_KEY = type(HOTKEY.key) == "string" and HOTKEY.key or DEFAULTS.hotkey.key
    local HOTKEY_CODE = hs.keycodes.map[HOTKEY_KEY]
    local TAP_SECONDS = math.min(0.30, HOLD_SECONDS)
    local required_mods = { cmd = false, shift = false, alt = false, ctrl = false, fn = false }
    for _, mod in ipairs(HOTKEY_MODS) do required_mods[mod] = true end

    local ZOOM_KEY = type(ZOOM.key) == "string" and ZOOM.key or DEFAULTS.zoom_hotkey.key
    local ZOOM_CODE = hs.keycodes.map[ZOOM_KEY]
    local zoom_mods = { cmd = false, shift = false, alt = false, ctrl = false, fn = false }
    for _, mod in ipairs(type(ZOOM.mods) == "table" and ZOOM.mods or DEFAULTS.zoom_hotkey.mods) do
        zoom_mods[mod] = true
    end
    -- How long X may wait for its modifier before it is treated as plain typing.
    local ZOOM_CHORD_NS = 250 * 1e6

    -- The zoom chord must match exactly, so Option+Shift+X still reaches the app.
    local function zoom_chord(flags)
        for mod, required in pairs(zoom_mods) do
            if (flags[mod] or false) ~= required then return false end
        end
        return true
    end

    local function combo_label()
        local names = {}
        for _, m in ipairs(HOTKEY_MODS) do
            names[#names + 1] = m:sub(1, 1):upper() .. m:sub(2)
        end
        names[#names + 1] = HOTKEY_KEY:upper()
        return table.concat(names, "+")
    end

    local function cancel_hold()
        local st = state()
        if st.hold_timer then
            st.hold_timer:stop()
            st.hold_timer = nil
        end
        hide_progress()
    end

    local function start_hold()
        local st = state()
        if st.hold_timer or st.job then return end
        log("hold started, %gs", HOLD_SECONDS)
        local deadline = hs.timer.absoluteTime() / 1e9 + HOLD_SECONDS
        st.hold_timer = hs.timer.doAfter(HOLD_SECONDS, function()
            st.hold_timer = nil
            if st.job then
                log("hold: an operation is still running, this press does nothing")
                hide_progress()
                return
            end
            run(function()
                -- Mission Control can ignore requests with modifiers still down.
                -- Start immediately on release, with a cap for continued holds.
                for _ = 1, 14 do
                    local flags = hs.eventtap.checkKeyboardModifiers()
                    local down = false
                    for _, m in ipairs(HOTKEY_MODS) do if flags[m] then down = true end end
                    if not down then break end
                    sleep_ms(25)
                end
                -- Decided here, not in the timer: whether the recorded session is
                -- still there can only be told from inside the job (spacectl runs
                -- there). A state file left over from before an app restart would
                -- otherwise restore nothing and eat the press.
                local saved = read_state()
                if saved and not session_is_live(saved) then
                    log("hold: the recorded session is gone, tiling instead of restoring")
                    drop_stale_session(saved)
                    saved = nil
                end
                if saved then leave() else enter() end
            end)
        end)
        local ok, err = pcall(show_progress, deadline)
        if not ok then log("countdown unavailable: %s", err) end
    end

    local function release_hold()
        local st = state()
        if st.armed and st.hold_timer then log("cancelled early") end
        st.armed = false
        if st.hold_timer then cancel_hold() end
    end

    local function combo_down(flags, allow_missing)
        for mod, required in pairs(required_mods) do
            if flags[mod] and not required then return false end
            if required and not flags[mod] and not allow_missing then return false end
        end
        return true
    end

    local function defer_in_target(ev, flags)
        if not combo_down(flags, true) then return nil end
        local app = hs.application.frontmostApplication()
        if not app then return nil end
        local bundle = app:bundleID()
        for _, target in ipairs(APP_BUNDLES) do
            if bundle == target then return { down = ev:copy(), pid = app:pid() } end
        end
    end

    local function maybe_arm(flags)
        local st = state()
        if not st.x_down or not combo_down(flags) then return end
        if st.pending_key then
            st.pending_key = nil
            st.captured = true
        end
        st.block_repeats = true
        -- The hold timer, not `armed`, says whether a gesture is in flight: an
        -- `armed` we never cleared must not cost the next press its gesture.
        if not st.job and not st.hold_timer then
            st.armed = true
            start_hold()
        end
    end

    -- Our own keystrokes (the zoom shortcuts, and a chord handed back to the app)
    -- must not be read as user input. Only those key codes are let through, so a
    -- real key press that lands in the same moment still gets its bookkeeping.
    local ZOOM_SYNTH_CODES = {
        [ZOOM_RESET_KEY] = true,
        [ZOOM_OUT_KEY] = true,
        [ZOOM_IN_KEY] = true,
    }

    local function synthetic_event(st, code)
        if st.synthetic_keys and st.synthetic_keys > 0 and ZOOM_SYNTH_CODES[code] then
            return true
        end
        if st.replaying and st.replaying > 0 and code == ZOOM_CODE then return true end
        return false
    end

    local function handle_zoom_key_event(st, ev, t, flags, types, code)
        if not (ZOOM_CODE and code == ZOOM_CODE) then return false end
        if st.zoom_key then
            if t == types.keyUp then
                st.zoom_key = false
                return true
            end
            -- A keyUp we never saw must not swallow the next press.
            if t ~= types.keyDown
                or hs.timer.absoluteTime() - (st.zoom_key_since or 0) < 2e9 then
                if t == types.keyDown then
                    log("zoom: key swallowed (no keyUp seen)")
                end
                return true
            end
            st.zoom_key = false
        end
        if t == types.keyDown then
            if zoom_chord(flags) then
                -- Cheap checks only; the accessibility work runs from a timer.
                local sid, why = tiled_space()
                if sid then
                    st.zoom_key = true
                    st.zoom_key_since = hs.timer.absoluteTime()
                    st.pending_key = nil
                    st.zoom_wait = nil
                    local down = ev:copy()
                    hs.timer.doAfter(0, function() start_zoom(down) end)
                    return true
                elseif why == "the focused Space is not tiled" then
                    log("zoom: key passed through (%s)", why)
                end
            elseif not combo_down(flags) then
                -- X before Option: hold the press until the chord forms.
                st.zoom_wait = { down = ev:copy(),
                    expires = hs.timer.absoluteTime() + ZOOM_CHORD_NS }
            end
        elseif t == types.keyUp then
            st.zoom_wait = nil
        end
        return false
    end

    local function handle_pending_key(st, ev, t, flags, types, is_key)
        if not (st.pending_key and (t == types.keyDown or (is_key and t == types.keyUp))) then
            return false
        end
        if is_key and t == types.keyDown and combo_down(flags) then
            maybe_arm(flags)
            return true, true
        end
        local pending = st.pending_key
        st.pending_key = nil
        if is_key and t == types.keyUp then st.x_down = false end
        local app = hs.application.frontmostApplication()
        if not app or app:pid() ~= pending.pid then return true, is_key end
        -- Post both events together so fast typing (e.g. "xy") stays ordered.
        return true, true, { pending.down, ev:copy() }
    end

    local function handle_flags_changed(st, flags)
        -- Option landed after X: the chord forms now, so zoom takes the key.
        local wait = st.zoom_wait
        if wait and hs.timer.absoluteTime() > wait.expires then
            st.zoom_wait = nil
            wait = nil
        end
        if wait and not st.zoom_key and zoom_chord(flags) then
            st.zoom_wait = nil
            st.pending_key = nil
            st.x_down = false
            local sid, why = tiled_space()
            if sid then
                st.zoom_key = true
                st.zoom_key_since = hs.timer.absoluteTime()
                hs.timer.doAfter(0, function() start_zoom(wait.down) end)
            else
                if why == "the focused Space is not tiled" then
                    log("zoom: key passed through (%s)", why)
                end
                replay_zoom_key(wait.down)
            end
            return true
        end
        -- x may already be down; arm as soon as both modifiers land.
        if st.armed and not combo_down(flags) then
            release_hold()
        else
            maybe_arm(flags)
        end
        return false
    end

    local function handle_key_event(st, ev, t, flags, types)
        if t == types.keyDown then
            if st.x_down and st.block_repeats then return true, true end
            if ev:getProperty(hs.eventtap.event.properties.keyboardEventAutorepeat) == 1 then
                return true, (st.block_repeats or combo_down(flags))
            end
            st.x_down = true
            st.captured = combo_down(flags)
            st.shortcut = nil
            if st.captured then
                local app = hs.application.frontmostApplication()
                st.shortcut = { down = ev:copy(), pid = app and app:pid(),
                    expires = hs.timer.absoluteTime() + TAP_SECONDS * 1e9 }
            else
                st.pending_key = defer_in_target(ev, flags)
            end
            maybe_arm(flags)
            return true, (st.captured or st.pending_key ~= nil)
        elseif t == types.keyUp then
            local shortcut = st.shortcut
            local captured = st.captured
            st.captured = false
            st.shortcut = nil
            st.x_down = false
            st.block_repeats = false
            if st.armed then release_hold() end
            if not shortcut then return true, captured end
            if hs.timer.absoluteTime() >= shortcut.expires then return true, true end
            local app = hs.application.frontmostApplication()
            if not app or app:pid() ~= shortcut.pid then return true, true end
            -- Use the original modifiers even if Shift or Cmd came up first.
            local down = shortcut.down
            return true, true, { down, down:copy():setType(types.keyUp) }
        end
        return false
    end

    local function tap_event(ev)
        local st = state()
        local t = ev:getType()
        local flags = ev:getFlags() or {}
        local types = hs.eventtap.event.types
        local code = ev:getKeyCode()
        local is_key = code == HOTKEY_CODE

        if synthetic_event(st, code) then return false end

        if handle_zoom_key_event(st, ev, t, flags, types, code) then return true end

        local handled, result, events = handle_pending_key(st, ev, t, flags, types, is_key)
        if handled then
            if events then return result, events end
            return result
        end

        if t == types.flagsChanged then
            if handle_flags_changed(st, flags) then return true end
        elseif is_key then
            handled, result, events = handle_key_event(st, ev, t, flags, types)
            if handled then
                if events then return result, events end
                return result
            end
        end
        return false
    end

    return {
        tap_event = tap_event,
        cancel_hold = cancel_hold,
        combo_label = combo_label,
        HOTKEY_KEY = HOTKEY_KEY,
        HOTKEY_CODE = HOTKEY_CODE,
    }
end

return M
