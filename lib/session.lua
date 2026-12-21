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
    local collect_all_target_windows = windows.collect_all_target_windows
    local plan_groups = windows.plan_groups
    local recency_ranks = windows.recency_ranks
    local position_less = windows.position_less
    local layout_frames = layout.layout_frames
    local frames_equal = layout.frames_equal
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
    local waitSwitched = spaces.waitSwitched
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
                    title = e.title, key = e.key, app = e.app,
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

    local function finish_enter(saved, groups, kept, plan, first, handles, started)
        -- Press the first new desktop thumbnail in the Mission Control that is
        -- still open. Pressing it both switches and closes Mission Control.
        local home = saved.spaces[1]
        if not pressDesktop(home) then error("无法切换到新桌面，已还原") end
        set_dock_autohide(true)
        local switchedAt = hs.timer.absoluteTime()
        log("enter: switched to %s", tostring(home))

        -- The Space in front is verified against its tiles; the others are
        -- placed again right after, see below.
        if not settle_frames(first, handles, false) then
            log("enter: some frames did not settle")
            hs.alert.show("部分窗口未能完全平铺，长按可还原")
        end
        log("enter: verified in %d ms", math.floor((hs.timer.absoluteTime() - switchedAt) / 1e6))

        -- Windows staged on the Spaces that are not in front were written while
        -- the Dock was still visible on the home Space, and macOS clamps a frame
        -- that reaches into the Dock's strip: a full-height tile stops at the
        -- Dock's edge and leaves a gap at the bottom of that Space. The Dock is
        -- hidden on the tiled Spaces now, so ask again for every tile there and
        -- wait for them to take it. A window that still refuses (an app that
        -- ignores background writes) is left to the Space-switch check.
        local rest = {}
        for _, p in ipairs(plan) do
            if p.target ~= 1 then rest[#rest + 1] = p end
        end
        if #rest > 0 then
            local short = 0
            for _, p in ipairs(rest) do
                local w = handles[p.id]
                local okFrame, frame = pcall(function() return w and w:frame() end)
                if okFrame and frame and not frames_equal(frame, p.want, 1) then
                    short = short + 1
                end
            end
            local placeStarted = hs.timer.absoluteTime()
            local settled = settle_frames(rest, handles, false, 1.5)
            log("enter: other Spaces %s, %d of %d were off tile, in %d ms",
                settled and "settled" or "not settled", short, #rest,
                math.floor((hs.timer.absoluteTime() - placeStarted) / 1e6))
        end

        if kept then
            local kh = handles[kept.id]
            local ks = kh and screen_of_window(kh) or screen_for_frame(kept.frame)
            saved.kept = { id = kept.id, space = kept.space or state().home_space,
                frame = kept.frame, home_screen = screen_uuid(ks),
                title = kept.title, key = kept.key, app = kept.app }
        else
            saved.kept = nil
        end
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
        else
            memory.kept = nil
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

    -- ---- adopting newly opened windows ----------------------------------------
    --
    -- While a finished tiling is live, a new window of a configured app joins the
    -- first Space that has room (3 -> 4 puts it bottom-left, under the stretched
    -- left window), upgrades the kept window into a fresh Space when every Space
    -- is full, or becomes the kept window on the home Space when nothing was left
    -- behind. The same state.json is extended before anything moves, so a
    -- long-press still restores every window's original frame, font and Space.

    local function valid_rect(f)
        return type(f) == "table"
            and type(f.x) == "number" and type(f.y) == "number"
            and type(f.w) == "number" and type(f.h) == "number"
            and f.w > 0 and f.h > 0
    end

    local function copy_frame(f)
        return { x = f.x, y = f.y, w = f.w, h = f.h }
    end

    local function same_frame(a, b)
        return valid_rect(a) and valid_rect(b)
            and a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h
    end

    local function home_screen_for(handles, id, frame, screen)
        local h = handles and handles[id]
        local found = nil
        if h then found = screen_of_window(h) end
        if not found and valid_rect(frame) then found = screen_for_frame(frame) end
        if not found then found = screen end
        return screen_uuid(found)
    end

    local function kept_differs(saved_kept, kept)
        if type(saved_kept) ~= "table" then return true end
        return saved_kept.id ~= kept.id or saved_kept.space ~= kept.space
            or saved_kept.home_screen ~= kept.home_screen
            or saved_kept.key ~= kept.key or saved_kept.title ~= kept.title
            or saved_kept.app ~= kept.app or not same_frame(saved_kept.frame, kept.frame)
    end

    local function group_entries(saved, target)
        local group = {}
        for _, e in ipairs(saved.windows) do
            if (e.target or 1) == target then group[#group + 1] = e end
        end
        return group
    end

    -- Replace one group's entries in saved.windows while keeping each group's
    -- relative order, which is the slot order every layout function relies on.
    local function replace_group_entries(saved, target, entries)
        local out = {}
        local inserted = false
        for _, e in ipairs(saved.windows) do
            if (e.target or 1) == target then
                if not inserted then
                    for _, ne in ipairs(entries) do out[#out + 1] = ne end
                    inserted = true
                end
            else
                out[#out + 1] = e
            end
        end
        if not inserted then
            for _, ne in ipairs(entries) do out[#out + 1] = ne end
        end
        saved.windows = out
    end

    local function assign_group_tiles(saved, screen, target)
        local group = group_entries(saved, target)
        local frames = layout_frames(screen, #group)
        for i, e in ipairs(group) do
            local f = frames[i]
            if f then e.tile = copy_frame(f) end
        end
        return group
    end

    local function group_plan(saved, target)
        local plan = {}
        for _, e in ipairs(group_entries(saved, target)) do
            if valid_rect(e.tile) then
                plan[#plan + 1] = { id = e.id, target = target,
                    want = hs.geometry.rect(e.tile.x, e.tile.y, e.tile.w, e.tile.h) }
            end
        end
        return plan
    end

    local function cancel_zoom_in(entries)
        local st = state()
        local zoom = st.zoom
        if not zoom then return nil end
        for _, e in ipairs(entries) do
            if e.id == zoom.id then
                if st.zoom_timer then
                    st.zoom_timer:stop()
                    st.zoom_timer = nil
                end
                st.zoom = nil
                st.zoom_seq = (st.zoom_seq or 0) + 1
                log("zoom: window %d reset because its group was re-tiled", e.id)
                return e.id
            end
        end
        return nil
    end

    local function wait_handles_for(ids, tries)
        local handles = target_handles()
        for _ = 1, tries or 12 do
            local missing = false
            for _, id in ipairs(ids) do
                if not handles[id] then
                    missing = true
                    break
                end
            end
            if not missing then return handles end
            sleep_ms(80)
            handles = target_handles()
        end
        return handles
    end

    local function destroy_unused_space(sid)
        local destroyed = spacectl("destroy-space", tostring(sid))
        if not destroyed then
            sleep_ms(250)
            destroyed = spacectl("destroy-space", tostring(sid))
        end
        if not destroyed then
            log("adopt: could not destroy unused space %s", tostring(sid))
        end
    end

    local function space_has_windows(sid)
        local ok, list = pcall(spacectl, "windows")
        if not ok or type(list) ~= "table" then return nil end
        for _, w in ipairs(list) do
            if type(w.spaces) == "table" and #w.spaces == 1 and w.spaces[1] == sid then
                return true
            end
        end
        return false
    end

    -- The job flag makes the Space watcher skip its own Stage Manager handling,
    -- so moving into a tiled Space must turn Stage Manager off here: the user
    -- may be opening the window while looking at the home Space, where their
    -- own setting (possibly on) is in effect.
    local function ensure_stage_manager_off()
        if read_stage_manager() then
            set_stage_manager(false)
            sleep_ms(500)
        end
    end

    local function focused_space_now()
        local ok, current = pcall(hs.spaces.focusedSpace)
        if ok and current then return tonumber(current) end
        return nil
    end

    local function switch_to_space(sid, mc_open)
        if focused_space_now() == tonumber(sid) then
            if mc_open then closeMissionControl() end
            return true
        end
        -- An instant switch avoids the Mission Control open/close animations and
        -- the slow AX tree walks behind them. Mission Control stays for the paths
        -- that already have it on screen (a freshly created Space).
        if not mc_open then
            local res = spacectl("focus", tostring(sid))
            if type(res) == "table" and res.focused and tonumber(res.space) == tonumber(sid) then
                return true
            end
            log("adopt: spacectl focus %s failed, using Mission Control", tostring(sid))
        end
        local ok = false
        if mc_open then
            ok = pressDesktop(sid)
        elseif openMissionControl() then
            ok = pressDesktop(sid)
        end
        if not ok then
            ok = waitSwitched(sid) or currentSpace() == sid
        end
        return ok
    end

    local function settle_adopted_group(saved, target, new_ids, mc_open)
        local sid = saved.spaces[target]
        if not sid then return false, false end
        local switched = switch_to_space(sid, mc_open)
        if not switched then
            log("adopt: could not switch to space %s", tostring(sid))
            hs.alert.show("tile4x: 无法切换到目标桌面")
            local handles = target_handles()
            stage_frames(group_plan(saved, target), handles)
            return false, false
        end
        set_dock_autohide(true)
        if new_ids and #new_ids > 0 then
            local handles = wait_handles_for(new_ids)
            local ready = {}
            for _, id in ipairs(new_ids) do
                if handles[id] then ready[#ready + 1] = id end
            end
            if #ready > 0 then normalize_fonts(handles, ready, TILE_ZOOM_LEVEL) end
        end
        local plan = group_plan(saved, target)
        local plan_ids = {}
        for _, p in ipairs(plan) do plan_ids[#plan_ids + 1] = p.id end
        local handles = wait_handles_for(plan_ids)
        stage_frames(plan, handles)
        local settled = settle_frames(plan, handles, false)
        if not settled then
            log("adopt: some frames in space %s did not settle", tostring(sid))
        end
        return true, settled
    end

    local function update_adopted_memory(saved)
        local memory = read_memory()
        local kept = type(saved.kept) == "table" and saved.kept or nil
        if kept and kept.key then
            memory.kept = { key = kept.key, title = kept.title, app = kept.app }
        else
            memory.kept = nil
        end
        local layout, slots = {}, {}
        for _, e in ipairs(saved.windows) do
            local target = e.target or 1
            local slot = (slots[target] or 0) + 1
            slots[target] = slot
            if e.key then
                layout[#layout + 1] = { key = e.key, title = e.title, app = e.app,
                    target = target, slot = slot }
            end
        end
        if #layout > 0 then memory.layout = layout end
        write_memory(memory)
    end

    local function find_live_kept(saved, all, by_id, tracked, handles, home_space, screen)
        local saved_kept = type(saved.kept) == "table" and saved.kept or nil
        local live = nil
        -- Closing a tiled window can leave a Space partially filled while the
        -- kept window stays home, so a recorded kept window is valid at any
        -- tiled count. Only the memory fallback below needs whole Spaces.
        if saved_kept and saved_kept.id then
            local candidate = by_id[saved_kept.id]
            if candidate and not tracked[saved_kept.id] then live = candidate end
        end
        if not live and not saved_kept and #saved.windows % 4 == 0 then
            local memory = read_memory()
            local want = type(memory.kept) == "table" and memory.kept or nil
            if want and want.key then
                for _, candidate in ipairs(all) do
                    if not tracked[candidate.id] and candidate.key == want.key
                        and candidate.space == home_space
                        and (not want.app or candidate.app == want.app) then
                        live = candidate
                        break
                    end
                end
                if not live then
                    for _, candidate in ipairs(all) do
                        if not tracked[candidate.id] and candidate.key == want.key
                            and candidate.space == home_space then
                            live = candidate
                            break
                        end
                    end
                end
            end
        end
        if not live then return nil end
        -- The frame recorded at enter time is the one to restore: the user may
        -- have moved the kept window since then. Only an old state that predates
        -- saved.kept falls back to the window's current frame.
        local frame = (saved_kept and valid_rect(saved_kept.frame) and saved_kept.frame)
            or (valid_rect(live.frame) and live.frame)
        if not frame then return nil end
        local home_screen = (saved_kept and saved_kept.home_screen)
            or home_screen_for(handles, live.id, frame, screen)
        return {
            id = live.id,
            space = (saved_kept and saved_kept.space) or home_space,
            frame = copy_frame(frame),
            home_screen = home_screen,
            title = live.title or (saved_kept and saved_kept.title),
            key = live.key or (saved_kept and saved_kept.key),
            app = live.app or (saved_kept and saved_kept.app),
        }
    end

    local function adopt_new_windows(candidate_ids)
        local started = hs.timer.absoluteTime()
        local candidates = {}
        if type(candidate_ids) == "table" then
            for _, value in ipairs(candidate_ids) do
                candidates[#candidates + 1] = tonumber(value) or value
            end
        end
        if #candidates == 0 then return end

        local saved = read_state()
        if not saved or saved.pending then
            log("adopt: no finished session, ignored %d window(s)", #candidates)
            return
        end
        if not session_is_live(saved) then
            log("adopt: session is no longer live, ignored")
            return
        end
        local display = spacesSnapshot()
        if not display then
            log("adopt: cannot read Spaces")
            hs.alert.show("tile4x: 无法读取桌面，新窗口未自动收纳")
            return
        end
        local screen = screen_by_uuid(saved.screen) or screen_by_uuid(display.display)
            or screen_for_state(saved) or screen_for_state({ screen = display.display })
        if not screen then
            log("adopt: cannot find screen")
            return
        end

        local home_space = nil
        for _, e in ipairs(saved.windows) do
            if e.space then
                home_space = e.space
                break
            end
        end
        if not home_space then home_space = state().home_space or 1 end
        local snap = spacectl("spaces")
        if snap and not spaceExists(home_space, snap) then home_space = 1 end
        if #(saved.spaces or {}) == 0 then
            log("adopt: state has no tiled Spaces")
            return
        end

        local all, handles = nil, nil
        local function refresh()
            local ok, list, hs = pcall(collect_all_target_windows)
            if ok and type(list) == "table" then
                all, handles = list, hs
                return true
            end
            log("adopt: window list failed (%s)", tostring(list))
            return false
        end
        refresh()
        for _ = 1, 12 do
            local by_id = {}
            for _, w in ipairs(all or {}) do by_id[w.id] = w end
            local waiting = false
            for _, id in ipairs(candidates) do
                if not by_id[id] and handles and handles[id] then
                    local okStd, std = pcall(function()
                        local w = handles[id]
                        return w:isStandard() and not w:isMinimized() and not w:isFullScreen()
                    end)
                    if okStd and std then
                        waiting = true
                        break
                    end
                end
            end
            if not waiting then break end
            sleep_ms(100)
            refresh()
        end
        if not all then
            log("adopt: no live window snapshot, ignored")
            return
        end

        local by_id, tracked = {}, {}
        for _, w in ipairs(all) do by_id[w.id] = w end
        for _, e in ipairs(saved.windows) do tracked[e.id] = e end

        local dirty = false
        for _, e in ipairs(saved.windows) do
            local live = by_id[e.id]
            if live then
                if not e.key and live.key then e.key = live.key dirty = true end
                if not e.title and live.title then e.title = live.title dirty = true end
                if not e.app and live.app then e.app = live.app dirty = true end
            end
        end

        local kept = find_live_kept(saved, all, by_id, tracked, handles, home_space, screen)
        if kept and kept_differs(saved.kept, kept) then
            saved.kept = kept
            dirty = true
        end

        local ranks = recency_ranks()
        local fresh, seen = {}, {}
        for _, id in ipairs(candidates) do
            if not seen[id] then
                seen[id] = true
                local live = by_id[id]
                if live and not tracked[id] and not (kept and kept.id == id) then
                    fresh[#fresh + 1] = live
                end
            end
        end
        table.sort(fresh, function(a, b)
            local ra = ranks[a.id] or math.huge
            local rb = ranks[b.id] or math.huge
            if ra ~= rb then return ra < rb end
            return position_less(a, b)
        end)
        if #fresh == 0 then
            if dirty and not write_state(saved) then
                log("adopt: could not write recovered window record")
            end
            log("adopt: no new tiled window among %d candidate(s)", #candidates)
            return
        end

        local processed, failed = 0, 0
        local wrote_state = false
        local function warn(msg)
            log("adopt: %s", msg)
            hs.alert.show("tile4x: " .. msg)
        end

        for _, live in ipairs(fresh) do
            local k = #saved.spaces
            if k == 0 then break end
            local target = nil
            for g = 1, k do
                if #group_entries(saved, g) < 4 then
                    target = g
                    break
                end
            end
            local home_screen = home_screen_for(handles, live.id, live.frame, screen)

            if target then
                local last = group_entries(saved, target)
                local last_count = #last
                local entry = {
                    id = live.id,
                    space = home_space,
                    frame = copy_frame(live.frame),
                    target = target,
                    home_screen = home_screen,
                    title = live.title,
                    key = live.key,
                    app = live.app,
                }
                local old_tiles = {}
                for _, e in ipairs(last) do old_tiles[e] = e.tile end
                local prev_windows = {}
                for i, e in ipairs(saved.windows) do prev_windows[i] = e end
                -- 3 -> 4: the new window goes below the full-height left
                -- window (bottom-left), keeping the right column in place.
                local new_group = {}
                if last_count == 3 then
                    new_group = { last[1], last[2], entry, last[3] }
                else
                    for i, e in ipairs(last) do new_group[i] = e end
                    new_group[last_count + 1] = entry
                end
                replace_group_entries(saved, target, new_group)
                local group = assign_group_tiles(saved, screen, target)
                if not write_state(saved) then
                    saved.windows = prev_windows
                    for e, tile in pairs(old_tiles) do e.tile = tile end
                    warn("自动收纳新窗口失败：无法写入状态文件")
                    failed = failed + 1
                    break
                end
                wrote_state = true
                local sid = saved.spaces[target]
                ensure_stage_manager_off()
                -- Cursor's zoom is per window, and the new window still sits on the
                -- Space in front here: zoom it now, where it takes the focus, rather
                -- than after the move when the focus request is refused.
                local zoomed = 0
                if handles and handles[live.id] and focused_space_now() == live.space then
                    zoomed = normalize_fonts(handles, { live.id }, TILE_ZOOM_LEVEL)
                end
                if live.space ~= sid then
                    local moved, merr = move_group({ entry }, sid)
                    if not moved then
                        log("adopt: move window %d to %s failed (%s)",
                            live.id, tostring(sid), tostring(merr))
                        saved.windows = prev_windows
                        for e, tile in pairs(old_tiles) do e.tile = tile end
                        if not write_state(saved) then
                            log("adopt: could not roll back state after move failure")
                        else
                            wrote_state = true
                        end
                        warn("新窗口未能移入平铺桌面")
                        failed = failed + 1
                        break
                    end
                end
                local reset_id = cancel_zoom_in(group)
                local normalize_ids = {}
                if zoomed == 0 then
                    normalize_ids[#normalize_ids + 1] = live.id
                end
                if reset_id and reset_id ~= live.id then
                    normalize_ids[#normalize_ids + 1] = reset_id
                end
                local switched, settled = settle_adopted_group(saved, target, normalize_ids, false)
                if not switched or not settled then failed = failed + 1 end
                processed = processed + 1

            elseif kept then
                local before = {}
                local display_now = spacesSnapshot()
                if not display_now then
                    warn("无法读取桌面，新窗口未自动收纳")
                    failed = failed + 1
                    break
                end
                for _, s in ipairs((display_now and display_now.spaces) or {}) do
                    before[s.id] = true
                end
                ensure_stage_manager_off()
                if not openMissionControl("mc.spaces.add") then
                    warn("无法打开 Mission Control，新窗口未自动收纳")
                    failed = failed + 1
                    break
                end
                local new_sid, create_err = create_space(before)
                if not new_sid then
                    closeMissionControl()
                    log("adopt: create space failed: %s", tostring(create_err))
                    warn("新建桌面失败，新窗口未自动收纳")
                    failed = failed + 1
                    break
                end
                local next_target = k + 1
                local kept_entry = {
                    id = kept.id,
                    space = kept.space or home_space,
                    frame = copy_frame(kept.frame),
                    target = next_target,
                    home_screen = kept.home_screen
                        or home_screen_for(handles, kept.id, kept.frame, screen),
                    title = kept.title,
                    key = kept.key,
                    app = kept.app,
                }
                local new_entry = {
                    id = live.id,
                    space = home_space,
                    frame = copy_frame(live.frame),
                    target = next_target,
                    home_screen = home_screen,
                    title = live.title,
                    key = live.key,
                    app = live.app,
                }
                local prev_kept = saved.kept
                local prev_spaces, prev_windows = #saved.spaces, #saved.windows
                saved.spaces[prev_spaces + 1] = new_sid
                saved.windows[prev_windows + 1] = kept_entry
                saved.windows[prev_windows + 2] = new_entry
                saved.kept = nil
                local group = assign_group_tiles(saved, screen, next_target)
                if not write_state(saved) then
                    saved.spaces[prev_spaces + 1] = nil
                    saved.windows[prev_windows + 1] = nil
                    saved.windows[prev_windows + 2] = nil
                    saved.kept = prev_kept
                    closeMissionControl()
                    destroy_unused_space(new_sid)
                    warn("自动收纳新窗口失败：无法写入状态文件")
                    failed = failed + 1
                    break
                end
                wrote_state = true
                local reset_id = cancel_zoom_in(group)
                local moved, merr = move_group({ kept_entry, new_entry }, new_sid)
                if not moved then
                    log("adopt: moving group to new space failed (%s)", tostring(merr))
                    closeMissionControl()
                    local occupied = space_has_windows(new_sid)
                    if occupied == false then
                        saved.spaces[prev_spaces + 1] = nil
                        saved.windows[prev_windows + 1] = nil
                        saved.windows[prev_windows + 2] = nil
                        saved.kept = prev_kept
                        if not write_state(saved) then
                            log("adopt: could not roll back state after move failure")
                        else
                            wrote_state = true
                        end
                        destroy_unused_space(new_sid)
                        kept = prev_kept
                        warn("新窗口未能移入新桌面")
                        failed = failed + 1
                        break
                    end
                    warn("新窗口部分移入新桌面，长按可还原")
                    failed = failed + 1
                    kept = nil
                    processed = processed + 1
                else
                    kept = nil
                    local normalize_ids = { kept_entry.id, live.id }
                    if reset_id and reset_id ~= kept_entry.id and reset_id ~= live.id then
                        normalize_ids[#normalize_ids + 1] = reset_id
                    end
                    local switched, settled = settle_adopted_group(saved, next_target,
                        normalize_ids, true)
                    if not switched or not settled then failed = failed + 1 end
                    processed = processed + 1
                end

            else
                local kept_entry = {
                    id = live.id,
                    space = home_space,
                    frame = copy_frame(live.frame),
                    home_screen = home_screen,
                    title = live.title,
                    key = live.key,
                    app = live.app,
                }
                local prev_kept = saved.kept
                saved.kept = kept_entry
                if not write_state(saved) then
                    saved.kept = prev_kept
                    warn("自动收纳新窗口失败：无法写入状态文件")
                    failed = failed + 1
                    break
                end
                wrote_state = true
                local moved = true
                if live.space ~= home_space then
                    local okMove, merr = move_group({ kept_entry }, home_space)
                    moved = okMove and true or false
                    if not moved then
                        log("adopt: move kept window %d to home %s failed (%s)",
                            live.id, tostring(home_space), tostring(merr))
                        warn("新窗口未能移回主桌面")
                        failed = failed + 1
                    end
                end
                if moved then
                    if switch_to_space(home_space, false) then
                        set_stage_manager(home_stage_manager(saved))
                        set_dock_autohide(home_autohide(saved))
                    else
                        log("adopt: could not switch to home space %s", tostring(home_space))
                        failed = failed + 1
                    end
                end
                kept = kept_entry
                processed = processed + 1
            end
        end

        if processed > 0 then
            update_adopted_memory(saved)
        elseif dirty and not wrote_state then
            if not write_state(saved) then
                log("adopt: could not write recovered window record")
            end
        end
        log("adopt: %d new window(s), %d processed, %d failed, in %d ms",
            #fresh, processed, failed, math.floor((hs.timer.absoluteTime() - started) / 1e6))
    end

    -- ---- reflowing after a window closes --------------------------------------
    --
    -- Removing a window reflows only its own Space: the remaining windows keep
    -- their grid order and fill the standard layout again (4 -> 3 stretches the
    -- left column, 3 -> 2 expands to two full-height columns). When the closed
    -- window was the top-left tile, the bottom-left window takes over the
    -- stretched left column while the right column stays put. A Space whose last
    -- window closed is deleted; closing the last tiled window ends the session
    -- and puts the home Dock and Stage Manager settings back.

    local function remaining_after_close(remaining, old_count, closed_slot)
        if old_count == 4 and closed_slot == 1 and #remaining == 3 then
            return { remaining[2], remaining[1], remaining[3] }
        end
        return remaining
    end

    local function destroy_closed_space(sid, backTo, closed)
        if not sid then return false end
        for attempt = 1, 6 do
            local ok, rest = pcall(windows_only_on, sid)
            if not ok then
                log("close: cannot inspect space %s (%s)", tostring(sid), tostring(rest))
                return false
            end
            if #rest == 0 then break end
            local only_closed = true
            for _, w in ipairs(rest) do
                if not (closed and closed[w.id]) then
                    only_closed = false
                    break
                end
            end
            if not only_closed then
                for _, w in ipairs(rest) do
                    if not (closed and closed[w.id]) then
                        log("close: moving leftover %s window %d off space %s",
                            tostring(w.app), w.id, tostring(sid))
                        spacectl("move", tostring(w.id), tostring(backTo))
                    end
                end
            end
            if attempt < 6 then sleep_ms(80) end
        end
        local ok, rest = pcall(windows_only_on, sid)
        if not ok then
            log("close: cannot inspect space %s (%s)", tostring(sid), tostring(rest))
            return false
        end
        if #rest > 0 then
            local only_closed = true
            for _, w in ipairs(rest) do
                if not (closed and closed[w.id]) then
                    only_closed = false
                    break
                end
            end
            if not only_closed then
                log("close: space %s still has %d window(s), not destroying", tostring(sid), #rest)
                return false
            end
        end
        local res, err = spacectl("destroy-space", tostring(sid))
        if not res then
            log("close: destroy %s failed (%s), retrying", tostring(sid), tostring(err))
            sleep_ms(250)
            res, err = spacectl("destroy-space", tostring(sid))
        end
        if not res then
            log("close: destroy %s failed (%s)", tostring(sid), tostring(err))
            return false
        end
        log("close: destroyed space %s", tostring(sid))
        return true
    end

    local function close_windows(candidate_ids)
        local started = hs.timer.absoluteTime()
        local ids, seen = {}, {}
        for _, value in ipairs(candidate_ids or {}) do
            local id = tonumber(value) or value
            if id and not seen[id] then
                seen[id] = true
                ids[#ids + 1] = id
            end
        end
        if #ids == 0 then return end

        local saved = read_state()
        if not saved or saved.pending then
            log("close: no finished session, ignored %d window(s)", #ids)
            return
        end
        local closed = {}
        for _, id in ipairs(ids) do closed[id] = true end

        local home_space = nil
        for _, e in ipairs(saved.windows or {}) do
            if e.space then
                home_space = e.space
                break
            end
        end
        if not home_space and type(saved.kept) == "table" and saved.kept.space then
            home_space = saved.kept.space
        end
        if not home_space then home_space = state().home_space or 1 end
        local snap = spacectl("spaces")
        if snap and not spaceExists(home_space, snap) then home_space = 1 end

        local changed = false
        local affected = {}
        if type(saved.kept) == "table" and closed[saved.kept.id] then
            log("close: kept window %d closed", saved.kept.id)
            saved.kept = nil
            changed = true
        end

        for _, id in ipairs(ids) do
            local entry, index = nil, nil
            for i, e in ipairs(saved.windows or {}) do
                if e.id == id then
                    entry, index = e, i
                    break
                end
            end
            if entry then
                local target = entry.target or 1
                local group = group_entries(saved, target)
                local closed_slot = nil
                for i, e in ipairs(group) do
                    if e == entry or e.id == id then
                        closed_slot = i
                        break
                    end
                end
                local old_count = #group
                table.remove(saved.windows, index)
                local remaining = {}
                for i, e in ipairs(group) do
                    if i ~= closed_slot then remaining[#remaining + 1] = e end
                end
                remaining = remaining_after_close(remaining, old_count, closed_slot)
                replace_group_entries(saved, target, remaining)
                affected[target] = true
                changed = true
                log("close: window %d closed in space group %d (%d -> %d)",
                    id, target, old_count, #remaining)
            end
        end
        if not changed then
            log("close: none of %d window(s) is tracked", #ids)
            return
        end

        local st = state()
        if st.zoom and closed[st.zoom.id] then
            local zid = st.zoom.id
            if st.zoom_timer then
                st.zoom_timer:stop()
                st.zoom_timer = nil
            end
            st.zoom = nil
            st.zoom_seq = (st.zoom_seq or 0) + 1
            log("zoom: window %d closed", zid)
        end

        local old_spaces = saved.spaces or {}
        local new_spaces = {}
        local remap = {}
        local removed = {}
        for old_target = 1, #old_spaces do
            if #group_entries(saved, old_target) > 0 then
                new_spaces[#new_spaces + 1] = old_spaces[old_target]
                remap[old_target] = #new_spaces
            else
                removed[#removed + 1] = {
                    target = old_target,
                    sid = old_spaces[old_target],
                }
            end
        end
        for _, e in ipairs(saved.windows or {}) do
            local new_target = remap[e.target or 1]
            if new_target then e.target = new_target end
        end
        saved.spaces = new_spaces

        if #new_spaces == 0 then
            log("close: no tiled windows left, ending session")
            clear_state()
            if st.zoom_timer then
                st.zoom_timer:stop()
                st.zoom_timer = nil
            end
            st.zoom = nil
            st.zoom_seq = (st.zoom_seq or 0) + 1
            set_dock_autohide(home_autohide(saved))
            set_stage_manager(home_stage_manager(saved))
            for _, item in ipairs(removed) do
                destroy_closed_space(item.sid, home_space, closed)
            end
            log("close: session ended in %d ms",
                math.floor((hs.timer.absoluteTime() - started) / 1e6))
            return
        end

        local screen = screen_by_uuid(saved.screen) or screen_for_state(saved)
        if not screen then log("close: cannot find screen") end
        local pending_groups = {}
        for old_target in pairs(affected) do
            local new_target = remap[old_target]
            if new_target and screen then
                local group = assign_group_tiles(saved, screen, new_target)
                pending_groups[#pending_groups + 1] = {
                    target = new_target,
                    sid = saved.spaces[new_target],
                    reset_id = cancel_zoom_in(group),
                }
            end
        end
        table.sort(pending_groups, function(a, b) return a.target < b.target end)

        if not write_state(saved) then
            log("close: could not write state after window close")
        end
        update_adopted_memory(saved)

        local okCur, current = pcall(hs.spaces.focusedSpace)
        if not okCur then current = nil end
        for _, item in ipairs(pending_groups) do
            local plan = group_plan(saved, item.target)
            if #plan > 0 then
                local plan_ids = {}
                for _, p in ipairs(plan) do plan_ids[#plan_ids + 1] = p.id end
                local handles = wait_handles_for(plan_ids, 4)
                local is_current = current == item.sid
                if item.reset_id and is_current then
                    normalize_fonts(handles, { item.reset_id }, TILE_ZOOM_LEVEL)
                elseif item.reset_id then
                    log("close: zoomed window %d left for font reset when its space is shown",
                        item.reset_id)
                end
                stage_frames(plan, handles)
                if is_current then
                    local settled = settle_frames(plan, handles, false, 1.5)
                    if not settled then
                        log("close: some frames in space %s did not settle", tostring(item.sid))
                    end
                end
            end
        end

        for _, item in ipairs(removed) do
            destroy_closed_space(item.sid, home_space, closed)
        end
        log("close: handled %d closed window(s) in %d ms",
            #ids, math.floor((hs.timer.absoluteTime() - started) / 1e6))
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
            finish_enter(saved, groups, kept, plan, first, handles, started)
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
        adopt_new_windows = adopt_new_windows,
        close_windows = close_windows,
        cleanup_on_start = cleanup_on_start,
    }
end

return M
