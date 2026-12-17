local M = {}

function M.new(ctx)
    local core = ctx.core
    local store = ctx.store
    local windows = ctx.windows
    local layout = ctx.layout
    local fonts = ctx.fonts
    local state = core.state
    local log = core.log
    local sleep_ms = core.sleep_ms
    local spacectl = core.spacectl
    local set_dock_autohide = core.set_dock_autohide
    local home_autohide = core.home_autohide
    local set_stage_manager = core.set_stage_manager
    local home_stage_manager = core.home_stage_manager
    local read_state = store.read_state
    local write_state = store.write_state
    local target_handles = windows.target_handles
    local schedule_frame_fix = layout.schedule_frame_fix
    local fullscreen_now = fonts.fullscreen_now
    local poll_until = fonts.poll_until
    local level_for_space = fonts.level_for_space
    local step_window_font = fonts.step_window_font

    -- ---- Mission Control AX helpers ------------------------------------------

    local function wmAx()
        local wm = hs.application.applicationsForBundleID("com.apple.WindowManager")
        if #wm == 0 then return nil end
        return hs.axuielement.applicationElement(wm[1])
    end

    -- Synchronously find the first AX element whose AXIdentifier matches, walking
    -- AXChildren up to depth. Returns nil if not found.
    local function findByIdentifier(root, idstr, depth)
        if not root then return nil end
        depth = depth or 0
        if depth > 14 then return nil end
        if tostring(root:attributeValue("AXIdentifier")) == idstr then return root end
        local kids = root:attributeValue("AXChildren")
        if kids then
            for _, k in ipairs(kids) do
                local r = findByIdentifier(k, idstr, depth + 1)
                if r then return r end
            end
        end
        return nil
    end

    local function openMissionControl(required)
        -- Mission Control's AX tree is completely empty while it is closed, so a
        -- readable mc.spaces.list proves the UI is actually up.
        --
        -- hs.spaces's request is occasionally swallowed when it lands right on the
        -- tail of the hotkey, so fall back to the real Mission Control shortcut
        -- (Ctrl+Up) between attempts; both paths are driven by WindowManager itself,
        -- so either one produces a proper, clean Space.
        for attempt = 1, 4 do
            if attempt == 1 or attempt == 3 then
                hs.spaces.openMissionControl()
            else
                hs.eventtap.keyStroke({ "ctrl" }, "up")
            end
            for poll = 1, 20 do
                sleep_ms(poll <= 4 and 50 or 100)
                if findByIdentifier(wmAx(), required or "mc.spaces.list") then
                    log("openMissionControl: up on attempt %d", attempt)
                    return true
                end
            end
            log("openMissionControl: attempt %d did not take", attempt)
            pcall(hs.spaces.closeMissionControl)
            sleep_ms(500)
        end
        return false
    end

    local function closeMissionControl()
        if not findByIdentifier(wmAx(), "mc.spaces.list") then return end
        pcall(hs.spaces.closeMissionControl)
        -- Mission Control takes a moment to leave; the desktop thumbnails stay
        -- pressable until it does, so wait for the tree to go empty.
        for _ = 1, 20 do
            if not findByIdentifier(wmAx(), "mc.spaces.list") then break end
            sleep_ms(100)
        end
        -- The AX tree empties before the close animation ends; a frame set during
        -- the animation is applied in the scaled view and sticks undersized.
        sleep_ms(450)
    end

    local function main_display_uuid()
        local ok, screen = pcall(function()
            return hs.screen and hs.screen.mainScreen()
        end)
        if ok and screen then return layout.screen_uuid(screen) end
        return nil
    end

    local function spacesSnapshot(prefer_uuid)
        local snap = spacectl("spaces")
        if type(snap) ~= "table" or not snap[1] then return nil end
        local want = prefer_uuid or main_display_uuid()
        if want then
            for _, display in ipairs(snap) do
                if display.display == want then return display end
            end
        end
        return snap[1]
    end

    local function currentSpace()
        local display = spacesSnapshot()
        return display and display.current or nil
    end

    -- Returns sid's 1-based position among the display's Spaces and the Space count.
    local function indexOfSpace(sid)
        local display = spacesSnapshot()
        if not display then return nil, 0 end
        local list = display.spaces or {}
        for i, s in ipairs(list) do
            if s.id == sid then return i, #list end
        end
        return nil, #list
    end

    local function spaceExists(sid, snap)
        snap = snap or assert(spacectl("spaces"))
        for _, display in ipairs(snap) do
            for _, s in ipairs(display.spaces or {}) do
                if s.id == sid then return true end
            end
        end
        return false
    end

    -- Returns the desktop thumbnail buttons (left to right) from the Spaces bar.
    local function desktopThumbnails()
        local listEl = findByIdentifier(wmAx(), "mc.spaces.list")
        if not listEl then return {} end
        return listEl:attributeValue("AXChildren") or {}
    end

    -- Mission Control's desktop thumbnails are plain AXButtons. The press only
    -- registers once the open animation has finished; pressing during it is
    -- accepted but switches nothing. The thumbnails' frames are the reliable tell,
    -- so wait for them to stop moving before touching anything. A freshly added
    -- Space shows up in the window server before its thumbnail exists, so also
    -- wait until the bar holds exactly `expected` thumbnails; otherwise index idx
    -- could point at the wrong desktop.
    local function settledThumbnails(expected)
        local last = nil
        for _ = 1, 25 do
            local thumbs = desktopThumbnails()
            if #thumbs > 0 and (not expected or #thumbs == expected) then
                local sig = {}
                for i, t in ipairs(thumbs) do
                    local p = t:attributeValue("AXPosition")
                    local s = t:attributeValue("AXSize")
                    if p and s then
                        sig[i] = string.format("%.0f:%.0f:%.0f:%.0f", p.x, p.y, s.w, s.h)
                    end
                end
                local joined = table.concat(sig, "|")
                if joined ~= "" and joined == last then return thumbs end
                last = joined
            end
            sleep_ms(80)
        end
        return desktopThumbnails()
    end

    local function waitSwitched(sid)
        for _ = 1, 25 do
            if currentSpace() == sid then
                -- Let the Space-switch animation finish before anyone moves a
                -- window, otherwise frames are applied in the scaled Mission
                -- Control view and end up inset and undersized.
                for _ = 1, 20 do
                    if not findByIdentifier(wmAx(), "mc.spaces.list") then break end
                    sleep_ms(50)
                end
                -- Frames are already staged off-screen; leave a short guard for
                -- apps that rejected the background write before correcting them.
                sleep_ms(180)
                return true
            end
            sleep_ms(50)
        end
        return false
    end

    -- Press the desktop thumbnail for sid while Mission Control is open. Pressing a
    -- desktop thumbnail also closes Mission Control, so the caller gets a settled
    -- desktop back.
    --
    -- Retries never click by coordinate: the thumbnails report overlapping frames
    -- at y=-0.5 while Mission Control is up, so a synthetic click can land on the
    -- wrong desktop. Instead Mission Control is closed and reopened, which hands
    -- back a fresh, pressable AX tree. On failure Mission Control is left closed.
    local function pressDesktop(sid)
        for attempt = 1, 3 do
            if attempt > 1 then
                log("switch: attempt %d, reopening Mission Control", attempt)
                closeMissionControl()
                if currentSpace() == sid and waitSwitched(sid) then return true end
                sleep_ms(250)
                if not openMissionControl() then break end
            end
            local idx, total = indexOfSpace(sid)
            if not idx then
                log("switch: space %s does not exist", tostring(sid))
                break
            end
            local thumbs = settledThumbnails(total)
            if #thumbs ~= total then
                log("switch: %d thumbnails for %d spaces, not pressing", #thumbs, total)
            else
                thumbs[idx]:performAction("AXPress")
                if waitSwitched(sid) then return true end
            end
        end
        log("switch: could not switch to space %s", tostring(sid))
        closeMissionControl()
        return false
    end

    -- ---- Space changes --------------------------------------------------------
    --
    -- Leaving the home Space for a tiled one: the live Stage Manager setting is
    -- the user's (they may have toggled it since enter()), so record it before
    -- switching it off. Async because the Space watcher runs outside a coroutine.
    local function capture_stage_manager_then_off()
        local st = state()
        st.stage_seq = (st.stage_seq or 0) + 1
        local seq = st.stage_seq
        local function read()
            st.stage_read_task = hs.task.new("/usr/bin/defaults", function(rc, out)
                if st.stage_seq ~= seq then return end
                if st.job then return end
                local saved = read_state()
                if saved and not saved.pending then
                    local on = rc == 0 and tostring(out):match("%d") == "1"
                    if saved.stage_manager ~= on then
                        saved.stage_manager = on
                        write_state(saved)
                        log("stage-manager: home value is now %s", on and "on" or "off")
                    end
                end
                if st.on_tiled then set_stage_manager(false) end
            end, { "read", "com.apple.WindowManager", "GloballyEnabled" })
            if not st.stage_read_task or not st.stage_read_task:start() then
                log("cannot read stage-manager setting")
                set_stage_manager(false)
            end
        end
        -- Putting the home value back is a `defaults write` that runs async. A
        -- quick bounce back into the tiled Space would read before it lands, see
        -- the "off" a tiled Space had, and save that as the user's own value —
        -- Stage Manager would then stay gone on the home Space. Wait it out.
        local wait_started = hs.timer.absoluteTime()
        local function settle()
            if st.stage_seq ~= seq then return true end
            local task = st.stage_task
            if task and task:isRunning() then
                if (hs.timer.absoluteTime() - wait_started) / 1e6 < 2000 then return false end
            end
            return true
        end
        if settle() then return read() end
        local poll
        poll = hs.timer.doEvery(0.01, function()
            if not settle() then return end
            poll:stop()
            if st.stage_seq == seq then read() end
        end)
    end

    -- Also covers switches the user makes by swiping or Ctrl+arrow.
    local function apply_space_change()
        local st = state()
        -- A fullscreen Space hides the Space its window came from, so the one that
        -- was focused a moment ago goes into fullscreen. The unfullscreened event
        -- is driven by move notifications that an Electron window may not send, so
        -- this is its fallback: the window is polled until it is out.
        local ok, current = pcall(hs.spaces.focusedSpace)
        if ok and current then
            if st.fullscreen_check then st.fullscreen_check:stop() st.fullscreen_check = nil end
            local previous = st.focused_space
            st.focused_space = current
            -- Stays pending until the window steps out of fullscreen, so it does
            -- not pile up a poll of its own on every Space change.
            if previous and previous ~= current and not st.fullscreen_check
                and not st.fullscreen_watching then
                local function check(left)
                    st.fullscreen_check = nil
                    local h1 = target_handles()
                    for id, w in pairs(h1) do
                        if fullscreen_now(w) then
                            st.space_before_fullscreen = previous
                            -- The exit animation takes a moment; the window reads as
                            -- fullscreen until it is over.
                            poll_until(left, function()
                                local h = target_handles()
                                if state().job then return false end
                                if not h[id] then return false end
                                if not fullscreen_now(h[id]) then return true end
                                return nil
                            end)
                            st.fullscreen_check = hs.timer.doAfter(0.2, function()
                                st.fullscreen_check = nil
                                if state().job then return end
                                local h = target_handles()
                                if h[id] and not fullscreen_now(h[id]) then
                                    step_window_font(h[id], id,
                                        (level_for_space(st.space_before_fullscreen or previous)))
                                end
                            end)
                            return
                        end
                    end
                end
                check(240)
            end
        end
        local saved = read_state()
        if not saved then
            st.on_tiled = nil
            log("space change: no usable state, Dock and Stage Manager left as they are")
            return
        end
        local ok, current = pcall(hs.spaces.focusedSpace)
        if not ok or not current then return end
        local tiled = false
        for _, sid in ipairs(saved.spaces) do
            if sid == current then tiled = true end
        end
        if not tiled then
            -- A fullscreen window's own Space belongs to the desktop it came from.
            -- Treating it as the home Space would apply the home Dock and Stage
            -- Manager over the fullscreen window (Stage Manager regroups the
            -- windows behind it), and returning would read those back as the
            -- user's home values.
            for _, w in pairs(target_handles()) do
                if fullscreen_now(w) then return end
            end
        end
        local was = st.on_tiled
        st.on_tiled = tiled
        if was ~= tiled then
            log("space %s is %s (was %s)", tostring(current), tiled and "tiled" or "not tiled",
                tostring(was))
        end
        -- enter() and restore() drive Stage Manager themselves while they run: a
        -- switch back to the home Space in the middle of a restore must not turn it
        -- on early and regroup the windows that are still being put back.
        -- Otherwise it is only written when crossing between tiled and untiled
        -- Spaces, so a change the user makes on the home Space sticks. Written
        -- before the Dock: its strip takes longest to appear.
        if not st.job and was ~= tiled then
            st.stage_seq = (st.stage_seq or 0) + 1
            if tiled and was == false then
                capture_stage_manager_then_off()
            elseif tiled then
                -- First look after a (re)load: the live value may be our own "off",
                -- so it says nothing about the user's setting.
                set_stage_manager(false)
            else
                set_stage_manager(home_stage_manager(saved))
            end
        end
        set_dock_autohide(tiled or home_autohide(saved))
        if tiled and not saved.pending then schedule_frame_fix(current) end
    end

    -- The Space watcher runs outside the job machinery, where an error is only
    -- printed to the Hammerspoon console: without this the rest of the switch
    -- (the Dock and Stage Manager above all) would be dropped silently and the
    -- user would be left with the settings of the Space they came from.
    local function on_space_change()
        local ok, err = xpcall(apply_space_change, debug.traceback)
        if not ok then log("space change failed: %s", tostring(err)) end
    end

    return {
        wmAx = wmAx,
        findByIdentifier = findByIdentifier,
        openMissionControl = openMissionControl,
        closeMissionControl = closeMissionControl,
        spacesSnapshot = spacesSnapshot,
        currentSpace = currentSpace,
        indexOfSpace = indexOfSpace,
        spaceExists = spaceExists,
        desktopThumbnails = desktopThumbnails,
        settledThumbnails = settledThumbnails,
        waitSwitched = waitSwitched,
        pressDesktop = pressDesktop,
        capture_stage_manager_then_off = capture_stage_manager_then_off,
        apply_space_change = apply_space_change,
        on_space_change = on_space_change,
    }
end

return M
