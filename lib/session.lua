local M = {}

function M.new(ctx)
    local core = ctx.core
    local store = ctx.store
    local windows = ctx.windows
    local layout = ctx.layout
    local spaces = ctx.spaces
    local fonts = ctx.fonts
    local state = core.state
    local log = core.log
    local sleep_ms = core.sleep_ms
    local spacectl = core.spacectl
    local move_group = core.move_group
    local set_dock_autohide = core.set_dock_autohide
    local home_autohide = core.home_autohide
    local set_stage_manager = core.set_stage_manager
    local read_stage_manager = core.read_stage_manager
    local home_stage_manager = core.home_stage_manager
    local TILE_ZOOM_LEVEL = core.TILE_ZOOM_LEVEL
    local HOME_ZOOM_LEVEL = core.HOME_ZOOM_LEVEL
    local APP_BUNDLES = core.APP_BUNDLES
    local STATE_FILE = core.STATE_FILE
    local read_state = store.read_state
    local write_state = store.write_state
    local clear_state = store.clear_state
    local read_memory = store.read_memory
    local write_memory = store.write_memory
    local target_handles = windows.target_handles
    local collect_target_windows = windows.collect_target_windows
    local plan_groups = windows.plan_groups
    local layout_frames = layout.layout_frames
    local stage_frames = layout.stage_frames
    local settle_frames = layout.settle_frames
    local screen_uuid = layout.screen_uuid
    local screen_by_uuid = layout.screen_by_uuid
    local screen_for_frame = layout.screen_for_frame
    local screen_for_state = layout.screen_for_state
    local screen_of_window = layout.screen_of_window
    local fit_frame_to_screen = layout.fit_frame_to_screen
    local describe_screen = layout.describe_screen
    local wmAx = spaces.wmAx
    local findByIdentifier = spaces.findByIdentifier
    local openMissionControl = spaces.openMissionControl
    local closeMissionControl = spaces.closeMissionControl
    local spacesSnapshot = spaces.spacesSnapshot
    local currentSpace = spaces.currentSpace
    local spaceExists = spaces.spaceExists
    local pressDesktop = spaces.pressDesktop
    local fullscreen_now = fonts.fullscreen_now
    local unfullscreen_wait = fonts.unfullscreen_wait
    local fullscreen_targets = fonts.fullscreen_targets
    local fullscreen_watching = fonts.fullscreen_watching
    local normalize_fonts = fonts.normalize_fonts

    -- ---- restore --------------------------------------------------------------
    --
    -- Shared by leave(), enter()'s rollback and the startup cleanup. Windows are
    -- found by the Space they sit on, not by the ids saved at enter time: Cursor
    -- recreates its windows (new ids) when it reloads, and an id-only restore left
    -- those windows stranded on the temporary Space.

    local function cursor_pids()
        local pids = {}
        for _, b in ipairs(APP_BUNDLES) do
            for _, app in ipairs(hs.application.applicationsForBundleID(b)) do
                pids[#pids + 1] = app:pid()
            end
        end
        return pids
    end

    -- Windows that live only on sid (sticky "all desktops" windows are skipped),
    -- optionally limited to the given pids, sorted top-left to bottom-right.
    local function windows_only_on(sid, pids)
        local lists = {}
        if pids then
            for _, pid in ipairs(pids) do lists[#lists + 1] = assert(spacectl("windows", tostring(pid))) end
        else
            lists[1] = assert(spacectl("windows"))
        end
        local out = {}
        for _, list in ipairs(lists) do
            for _, w in ipairs(list) do
                if w.spaces and #w.spaces == 1 and w.spaces[1] == sid then out[#out + 1] = w end
            end
        end
        table.sort(out, function(a, b)
            if math.abs(a.y - b.y) > 40 then return a.y < b.y end
            return a.x < b.x
        end)
        return out
    end

    -- Keep the saved home frame exact while it still fits its screen. If a
    -- display shrank, rotated or went away, fit the window on an available
    -- screen instead of moving it off-screen.
    local function restore_frame_for(entry, saved)
        local f = entry and entry.frame
        if not layout.frames_equal(f, f, 0) then return nil end
        local screen = screen_by_uuid(entry.home_screen)
        if not screen then screen = screen_for_frame(f) end
        if not screen then screen = screen_for_state(saved) end
        local fit = screen and fit_frame_to_screen(f, screen) or nil
        if fit then
            return hs.geometry.rect(fit.x, fit.y, fit.w, fit.h)
        end
        return hs.geometry.rect(f.x, f.y, f.w, f.h)
    end

    local function build_restore_plan(entries, temps, backTo, saved)
        local plan = {}
        local byId, used, strangers = {}, {}, {}
        for _, e in ipairs(entries) do byId[e.id] = e end
        for _, sid in ipairs(temps) do
            for _, w in ipairs(windows_only_on(sid, cursor_pids())) do
                local e = byId[w.id]
                if e and not used[e] then
                    used[e] = true
                    plan[#plan + 1] = { id = w.id, entry = e }
                else
                    strangers[#strangers + 1] = w
                end
            end
        end
        -- Windows whose ids changed take the unused original frames in the
        -- same top-left to bottom-right order they were recorded in.
        local spare = {}
        for _, e in ipairs(entries) do
            if not used[e] then spare[#spare + 1] = e end
        end
        for i, w in ipairs(strangers) do
            if spare[i] then
                plan[#plan + 1] = { id = w.id, entry = spare[i] }
                log("restore: window %d not in state, mapped to saved %s", w.id, tostring(spare[i].id))
            else
                -- Not one of the windows the tiling moved, e.g. a transient window
                -- during a fullscreen exit. The leftover pass below takes it along
                -- if it is still there, and nothing depends on it if it is gone.
                log("restore: transient window %d on a tiled space, left for the leftover pass", w.id)
            end
        end
        -- A retry after a partial restore finds windows that were already moved
        -- home: they still need their recorded frame and font put back.
        local homeIds = {}
        for _, w in ipairs(windows_only_on(backTo, cursor_pids())) do homeIds[w.id] = true end
        for _, e in ipairs(entries) do
            if not used[e] and homeIds[e.id] then
                used[e] = true
                plan[#plan + 1] = { id = e.id, entry = e, on_home = true }
                log("restore: window %d already on space %s, placing it again", e.id, tostring(backTo))
            end
        end
        local groups = {}
        for _, p in ipairs(plan) do
            if p.entry then p.want = restore_frame_for(p.entry, saved) end
            if not p.on_home then
                local target = (p.entry and p.entry.space) or backTo
                groups[target] = groups[target] or {}
                table.insert(groups[target], p)
            end
        end
        return plan, groups
    end

    local function move_restore_groups(groups, backTo, plan, handles, opened)
        for target, group in pairs(groups) do
            local res, merr = move_group(group, target)
            if not res then
                log("restore: group move failed (%s), retrying individually", tostring(merr))
                for _, p in ipairs(group) do
                    if not spacectl("move", tostring(p.id), tostring(backTo)) then
                        if opened then closeMissionControl() end
                        return false
                    end
                end
            end
        end
        stage_frames(plan, handles)
        local moved = 0
        for _, group in pairs(groups) do moved = moved + #group end
        log("restore: moved %d window(s) back, %d placed", moved, #plan)
        return true
    end

    local function restore_fonts(plan, entries, backTo, saved)
        -- The tile font must not follow the windows home. Every window the state
        -- knows about that sits on the home Space now goes back to the home level:
        -- the plan covers ids Cursor replaced, the recorded ids a rollback that
        -- moved nothing.
        local wanted = {}
        for _, p in ipairs(plan) do wanted[p.id] = true end
        for _, e in ipairs(entries) do wanted[e.id] = true end
        local fontIds = {}
        for _, w in ipairs(windows_only_on(backTo, cursor_pids())) do
            if wanted[w.id] then fontIds[#fontIds + 1] = w.id end
        end
        -- Fresh handles: the moves above may have replaced the windows the plan
        -- was built with. Cursor can answer AX with no windows for a moment while
        -- it is redrawing, so keep asking before calling any of them gone.
        local handles_now = target_handles()
        for _ = 1, 12 do
            local missing = false
            for _, id in ipairs(fontIds) do
                if not handles_now[id] then missing = true break end
            end
            if not missing then break end
            sleep_ms(80)
            handles_now = target_handles()
        end
        -- A window that went fullscreen during the restore is left to the
        -- fullscreen watcher, which steps it once it is out (normalize_fonts()
        -- cannot reach it while it is fullscreen).
        for _, w in pairs(handles_now) do
            if wanted[w.id] and fullscreen_now(w) then fullscreen_watching(true) end
        end
        normalize_fonts(handles_now, fontIds, HOME_ZOOM_LEVEL)

        -- Stage Manager takes over only after the windows are back where they
        -- were; switching it on earlier would regroup them mid-restore.
        set_stage_manager(home_stage_manager(saved))
    end

    local function destroy_restore_spaces(temps, backTo)
        local done = true
        for _, sid in ipairs(temps) do
            -- Anything else the user parked on the temporary Space comes along too,
            -- so destroying it never takes a window with it.
            local rest = windows_only_on(sid)
            for _, w in ipairs(rest) do
                log("restore: moving leftover %s window %d off space %s", tostring(w.app), w.id, tostring(sid))
                spacectl("move", tostring(w.id), tostring(backTo))
            end
            if #rest > 0 then rest = windows_only_on(sid) end
            if #rest > 0 then
                log("restore: space %s still has %d window(s), not destroying", tostring(sid), #rest)
                done = false
            else
                local res, derr = spacectl("destroy-space", tostring(sid))
                if not res then
                    log("restore: destroy %s failed (%s)", tostring(sid), tostring(derr))
                    done = false
                else
                    log("restore: destroyed space %s", tostring(sid))
                end
            end
        end
        return done
    end

    -- Move everything recorded in `saved` back, switch home, restore frames and
    -- destroy every recorded Space once it is verifiably empty. Only the Spaces in
    -- saved.spaces are ever destroyed. Returns true when nothing is left to clean
    -- up.
    local function restore(saved, why)
        local sids = saved.spaces or {}
        local entries = saved.windows or {}
        local backTo = (entries[1] and entries[1].space) or 1
        local snap = assert(spacectl("spaces"))
        if not spaceExists(backTo, snap) then backTo = 1 end
        local temps = {}
        for _, sid in ipairs(sids) do
            if spaceExists(sid, snap) then temps[#temps + 1] = sid end
        end
        log("restore(%s): spaces=%d existing=%d back=%s entries=%d",
            why, #sids, #temps, tostring(backTo), #entries)
        state().home_space = backTo
        -- A rollback can start with Mission Control still up from the "+" press.
        closeMissionControl()
        -- With Stage Manager on the windows are rescaled into its strip and
        -- frames do not stick, so it has to be off while they are put back; the
        -- home value is written again once the frames are in place.
        if read_stage_manager() then
            set_stage_manager(false)
            sleep_ms(500)
        end

        local handles = target_handles()
        -- A window left fullscreen hides its Space and swallows the keystrokes
        -- meant for it, so it is taken out before anything is put back under it;
        -- normalize_fonts() below then steps it like the rest.
        local fs = fullscreen_targets(entries, handles)
        if #fs > 0 then
            log("restore: %d window(s) still fullscreen, leaving fullscreen first", #fs)
            unfullscreen_wait(fs)
            handles = target_handles()
        end

        local plan, groups = build_restore_plan(entries, temps, backTo, saved)
        -- Don't leave the user looking at an empty desktop during the return.
        local switching = (snap[1] and snap[1].current or backTo) ~= backTo
        local opened = switching and openMissionControl()
        if not move_restore_groups(groups, backTo, plan, handles, opened) then return false end

        if switching and not (opened and pressDesktop(backTo)) then
            log("restore: Mission Control switch failed, using spacectl focus")
            spacectl("focus", tostring(backTo))
        end
        if currentSpace() ~= backTo then
            log("restore: still not on space %s", tostring(backTo))
            return false
        end
        -- Once home is showing, the windows are reachable: the handles taken
        -- before the switch can miss those that were already on the home Space.
        handles = target_handles()
        stage_frames(plan, handles)
        set_dock_autohide(home_autohide(saved))

        if not settle_frames(plan, handles, true) then
            log("restore: some frames did not settle")
        end

        restore_fonts(plan, entries, backTo, saved)

        if #temps == 0 then return true end
        return destroy_restore_spaces(temps, backTo)
    end

    -- A session is alive while one of its Spaces still holds a window of the tiled
    -- app. Cursor quits and restarts with brand new window ids, so after a restart
    -- the recorded Spaces are empty and state.json describes nothing: restoring it
    -- moves nothing back, which looks to the user like the hotkey did not work, and
    -- the long-press is spent on it. Anything that cannot be told apart from a live
    -- session counts as live, so a hiccup never discards a real one.
    local function session_is_live(saved)
        local ok, live = pcall(function()
            local snap = spacectl("spaces")
            if not snap then return true end
            local pids = cursor_pids()
            for _, sid in ipairs(saved.spaces or {}) do
                if spaceExists(sid, snap) and #windows_only_on(sid, pids) > 0 then return true end
            end
            return false
        end)
        if not ok then
            log("session check failed (%s)", tostring(live))
            return true
        end
        return live
    end

    -- Clean up a session nothing is left of: restore() empties and destroys the
    -- Spaces it created and puts the Dock and Stage Manager back, then the state
    -- file goes away so the next long-press tiles instead of restoring nothing.
    local function drop_stale_session(saved)
        local ok, res = pcall(restore, saved, "stale")
        if not ok then
            log("stale session: cleanup failed (%s)", tostring(res))
        elseif not res then
            log("stale session: cleanup incomplete")
        end
        clear_state()
    end

    -- ---- enter / leave --------------------------------------------------------

    -- Press Mission Control's "+" and return the id of the Space that appeared.
    -- `before` holds every Space id seen so far, so the next call only looks for
    -- the one this press added.
    local function create_space(before)
        for attempt = 1, 2 do
            local add = findByIdentifier(wmAx(), "mc.spaces.add")
            if not add then return nil, "找不到新建桌面按钮" end
            add:performAction("AXPress")
            for _ = 1, 30 do
                sleep_ms(45)
                for _, s in ipairs((spacesSnapshot() or {}).spaces or {}) do
                    if not before[s.id] and s.type == 0 then return s.id end
                end
            end
            log("create_space: attempt %d did not take", attempt)
        end
        return nil, "新建桌面失败"
    end

    local function collect_enter_plan(screen, display)
        local found, handles = collect_target_windows(display.current)
        if #found == 0 then
            error("没有找到可平铺的窗口（检查 config.lua 里的 apps）")
        end
        -- A window left fullscreen on the home Space is still a tile4x window:
        -- it is taken out first, or it would stay behind at its own font.
        local all = target_handles()
        local fs = {}
        for id, w in pairs(all) do
            if fullscreen_now(w) then fs[#fs + 1] = { id = id, handle = w } end
        end
        if #fs > 0 then
            log("enter: %d window(s) fullscreen, leaving fullscreen first", #fs)
            unfullscreen_wait(fs)
            found, handles = collect_target_windows(display.current)
            if #found == 0 then
                error("没有找到可平铺的窗口（检查 config.lua 里的 apps）")
            end
        end
        local groups, kept = plan_groups(found)
        if #groups == 0 then error("没有可移动的窗口") end
        if screen then log("enter: screen %s", describe_screen(screen)) end

        local plan, entries, first = {}, {}, {}
        for g, group in ipairs(groups) do
            local frames = layout_frames(screen, #group)
            for i, e in ipairs(group) do
                local want = frames[i]
                local p = { id = e.id, want = want, target = g }
                plan[#plan + 1] = p
                if g == 1 then first[#first + 1] = p end
                local h = handles[e.id]
                local home = h and screen_of_window(h) or screen_for_frame(e.frame)
                entries[#entries + 1] = { id = e.id, space = e.space, frame = e.frame, target = g,
                    home_screen = screen_uuid(home),
                    tile = { x = want.x, y = want.y, w = want.w, h = want.h } }
            end
        end
        log("enter: %d window(s) over %d space(s)%s", #entries, #groups,
            kept and (string.format(", window %d stays on the home space", kept.id)) or "")
        return handles, groups, kept, plan, entries, first
    end

    local function prepare_enter_state(screen, entries, stageManager)
        local dock = spacectl("dock-autohide")
        local homeAutohide = type(dock) == "table" and dock.autohide == true
        state().home_space = currentSpace()
        state().space_before_fullscreen = nil

        -- From here on there is something to undo, so record it before the
        -- fonts change or any window moves; a failure below (or a crash or a
        -- reload) rolls back from it.
        return { spaces = {}, pending = true, screen = screen_uuid(screen), windows = entries,
            dock_autohide = homeAutohide, stage_manager = stageManager }
    end

    local function normalize_enter_fonts(handles, plan)
        -- Cursor's zoom is per window, so a window that was hover-zoomed, or
        -- one that was never zoomed at all, would show a different font than
        -- its neighbours. Every window is still on the home Space here, which
        -- is the only moment all of them can be reached at once.
        local fontIds = {}
        for _, p in ipairs(plan) do fontIds[#fontIds + 1] = p.id end
        normalize_fonts(handles, fontIds, TILE_ZOOM_LEVEL)
    end

    local function create_enter_spaces(groups, plan, saved, handles, display, started)
        local before = {}
        for _, s in ipairs(display.spaces) do before[s.id] = true end

        -- Create the clean Spaces via Mission Control's "+" button.
        if not openMissionControl("mc.spaces.add") then
            error("无法打开 Mission Control；请确认辅助功能权限已授予 Hammerspoon")
        end

        for g = 1, #groups do
            local newSpace, cerr = create_space(before)
            if not newSpace then closeMissionControl() error(cerr) end
            before[newSpace] = true
            saved.spaces[g] = newSpace
            if not write_state(saved) then error("无法写入状态文件 " .. STATE_FILE) end
            log("enter: new space %s (group %d/%d)", tostring(newSpace), g, #groups)
            -- The "+" press only registers once its animation has finished.
            if g < #groups then sleep_ms(350) end
        end

        for g, group in ipairs(groups) do
            local res, merr = move_group(group, saved.spaces[g])
            if not res then error("移动窗口失败: " .. tostring(merr)) end
        end
        stage_frames(plan, handles)
        log("enter: %d windows staged in %d ms", #plan, math.floor((hs.timer.absoluteTime() - started) / 1e6))
    end

    local function finish_enter(saved, groups, kept, first, handles, started)
        -- Press the first new desktop thumbnail in the Mission Control that is
        -- still open. Pressing it both switches and closes Mission Control.
        local home = saved.spaces[1]
        if not pressDesktop(home) then error("无法切换到新桌面，已还原") end
        set_dock_autohide(true)
        local switchedAt = hs.timer.absoluteTime()
        log("enter: switched to %s", tostring(home))

        -- Only the Space in front is verified here; the others are checked
        -- when the user switches to them, which is when a window that refused
        -- the background write accepts its frame.
        if not settle_frames(first, handles, false) then
            log("enter: some frames did not settle")
            hs.alert.show("部分窗口未能完全平铺，长按可还原")
        end
        log("enter: verified in %d ms", math.floor((hs.timer.absoluteTime() - switchedAt) / 1e6))

        saved.pending = false
        if not write_state(saved) then error("无法写入状态文件 " .. STATE_FILE) end
        -- Remember the arrangement this tiling produced: which window stayed on
        -- the home Space, and which window sat in which slot of which Space.
        -- Ids change with every app restart and the title changes with every
        -- file, the project does not. Only the last tiling is kept, so a session
        -- that went wrong cannot leave a stale arrangement behind, and a window
        -- without a name is left out rather than allowed to overwrite a memory
        -- that works.
        local memory = read_memory()
        if kept and kept.key then
            memory.kept = { key = kept.key, title = kept.title, app = kept.app }
        end
        local layout = {}
        for g, group in ipairs(groups) do
            for i, e in ipairs(group) do
                if e.key then
                    layout[#layout + 1] = { key = e.key, title = e.title, app = e.app,
                        target = g, slot = i }
                end
            end
        end
        if #layout > 0 then memory.layout = layout end
        write_memory(memory)
        log("enter: done in %d ms", math.floor((hs.timer.absoluteTime() - started) / 1e6))
    end

    local function enter()
        local started = hs.timer.absoluteTime()
        local saved = nil
        local stageManager = false
        local ok, err = pcall(function()
            -- A state file that describes a session nothing is left of (the app was
            -- quit and restarted, so its windows have new ids and sit on the home
            -- Space again) must not block tiling: clean it up and carry on.
            local existing = read_state()
            if existing then
                if session_is_live(existing) then error("已有整理中的桌面，请先还原") end
                log("enter: the recorded session is gone, starting over")
                drop_stale_session(existing)
            end
            local display = assert(spacesSnapshot(), "无法读取桌面")
            local screen = screen_by_uuid(display.display)
                or screen_for_state({ screen = display.display })
            if not screen then error("无法定位当前显示器") end

            -- Stage Manager regroups and rescales the windows, so their frames are
            -- only worth recording once it is off. Its original value goes into the
            -- state and comes back on the home Space.
            stageManager = read_stage_manager()
            if stageManager then
                set_stage_manager(false)
                sleep_ms(500)
            end

            local handles, groups, kept, plan, entries, first = collect_enter_plan(screen, display)
            saved = prepare_enter_state(screen, entries, stageManager)
            if not write_state(saved) then error("无法写入状态文件 " .. STATE_FILE) end

            normalize_enter_fonts(handles, plan)
            create_enter_spaces(groups, plan, saved, handles, display, started)
            finish_enter(saved, groups, kept, first, handles, started)
        end)
        if not ok then
            log("enter failed: %s", tostring(err))
            if saved then
                local rok, rres = pcall(restore, saved, "rollback")
                if rok and rres then
                    clear_state()
                else
                    log("rollback incomplete (%s), state kept for next start", tostring(rres))
                end
            elseif stageManager then
                -- Nothing was recorded yet, so there is no state for restore() to
                -- read: put Stage Manager back by hand.
                set_stage_manager(true)
            end
            hs.alert.show("tile4x: " .. tostring(err))
        end
    end

    local function leave()
        local started = hs.timer.absoluteTime()
        local st = state()
        -- restore() puts every window back on its recorded frame and back at the
        -- home font, so a zoomed window needs no extra step; just forget the zoom.
        st.zoom = nil
        st.zoom_seq = (st.zoom_seq or 0) + 1
        if st.zoom_timer then st.zoom_timer:stop() st.zoom_timer = nil end
        local ok, err = pcall(function()
            local saved = read_state()
            if not saved then error("没有可还原的状态") end
            log("leave: start")
            if not restore(saved, "leave") then
                error("还原未完成，再长按一次可重试")
            end
            clear_state()
            log("leave: done in %d ms", math.floor((hs.timer.absoluteTime() - started) / 1e6))
        end)
        if not ok then
            hs.alert.show("tile4x: " .. tostring(err))
            log("leave failed: %s", tostring(err))
        end
    end

    -- Runs once at load. A pending state means enter() never finished (failure,
    -- crash or reload mid-way); a finished state whose Spaces are all gone or hold
    -- no Cursor window is stale. Either way restore() puts things back and removes
    -- only the Spaces the state recorded.
    local function cleanup_on_start()
        local saved = read_state()
        if not saved then return end
        local why = nil
        if saved.pending then
            why = "pending"
        else
            local snap = assert(spacectl("spaces"))
            local pids = cursor_pids()
            local anySpace, anyWindow = false, false
            for _, sid in ipairs(saved.spaces) do
                if spaceExists(sid, snap) then
                    anySpace = true
                    if #windows_only_on(sid, pids) > 0 then anyWindow = true end
                end
            end
            if not anySpace then
                why = "space gone"
            elseif not anyWindow then
                why = "space empty"
            end
        end
        if not why then
            log("startup: tiled state for %d space(s) kept", #saved.spaces)
            return
        end
        local ok, res = pcall(restore, saved, "startup " .. why)
        if ok and res then
            clear_state()
            log("startup: cleaned up (%s)", why)
        else
            log("startup: cleanup incomplete (%s)", tostring(res))
        end
    end

    return {
        restore = restore,
        session_is_live = session_is_live,
        drop_stale_session = drop_stale_session,
        create_space = create_space,
        enter = enter,
        leave = leave,
        cleanup_on_start = cleanup_on_start,
    }
end

return M
