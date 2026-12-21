local M = {}

function M.new(core, store, windows)
    local state = core.state
    local sleep_ms = core.sleep_ms
    local log = core.log
    local GAP = core.GAP
    local read_state = store.read_state
    local write_state = store.write_state
    local target_handles = windows.target_handles

    local function main_screen()
        if not hs.screen then return nil end
        local ok, screen = pcall(function() return hs.screen.mainScreen() end)
        return ok and screen or nil
    end

    -- ---- layout ---------------------------------------------------------------
    --
    -- WindowServer clamps any frame that reaches into a reserved strip. The menu
    -- bar (and a notch under it) is reserved even with a hidden Dock, so
    -- screen:fullFrame() is not the area a window can fill: a top row requested at
    -- y=0 lands at the menu bar's lower edge while the bottom row is still measured
    -- from the screen bottom, and the two rows end up overlapping. screen:frame()
    -- gives the top edge that is actually free. Its height is not used because it
    -- also excludes a visible Dock, and the Dock is auto-hidden on the tiled Space;
    -- the usable area therefore runs from the current screen's top inset to the
    -- real bottom and uses the full width, whatever side the Dock is on.
    --
    -- Sizes are integers and the remainder goes to the bottom/right cell, so the
    -- four rects tile the area exactly with a GAP-sized cross and no fractional
    -- rounding drift.

    local function valid_number(v)
        return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
    end

    local function valid_rect(r)
        return type(r) == "table" and valid_number(r.x) and valid_number(r.y)
            and valid_number(r.w) and valid_number(r.h) and r.w > 0 and r.h > 0
    end

    local function read_rect(screen, method)
        if not screen then return nil end
        local ok, rect = pcall(function() return screen[method](screen) end)
        if ok and valid_rect(rect) then
            return { x = rect.x, y = rect.y, w = rect.w, h = rect.h }
        end
        return nil
    end

    local function usable_frame(screen)
        screen = screen or main_screen()
        local full = read_rect(screen, "fullFrame")
        local f = read_rect(screen, "frame")
        if not full and not f and screen then
            local main = main_screen()
            if main and main ~= screen then
                full = read_rect(main, "fullFrame")
                f = read_rect(main, "frame")
            end
        end
        local outer = full or f
        if not outer then
            -- No display information at all: keep layout arithmetic total instead
            -- of returning nil into frame placement.
            return { x = 0, y = 0, w = 1, h = 1 }
        end
        local top = outer.y
        if f then
            -- The authoritative top inset (menu bar / notch). Ignore a stale or
            -- impossible value instead of producing a negative-height row.
            local bottom = outer.y + outer.h
            if f.y >= outer.y and f.y < bottom - 1 and f.y - outer.y < outer.h * 0.5 then
                top = f.y
            end
        end
        local h = outer.y + outer.h - top
        if h < 1 then top, h = outer.y, outer.h end
        return { x = outer.x, y = top, w = outer.w, h = h }
    end

    -- Cursor cannot be resized below 400x270 points. On very small but still
    -- usable displays a 4-point centre gap can make half the screen 1-2 points too
    -- narrow for two windows side by side; shrink only the active split's gap in
    -- that case, down to zero, so the 2x2 grid still fits. Normal displays keep
    -- the configured gap unchanged.
    local MIN_TILE_W, MIN_TILE_H = 400, 270

    local function split_gap(length, lanes, min_side)
        local gap = tonumber(GAP) or 0
        if not valid_number(gap) or gap < 0 then gap = 0 end
        if lanes >= 2 then
            local room = length - lanes * min_side
            if room < 0 then room = 0 end
            gap = math.min(gap, room / (lanes - 1))
        end
        return math.max(0, gap)
    end

    local function layout_gap(f, count)
        local gap_x = split_gap(f.w, count >= 2 and 2 or 1, MIN_TILE_W)
        local gap_y = split_gap(f.h, count >= 3 and 2 or 1, MIN_TILE_H)
        return math.min(gap_x, gap_y)
    end

    local function split_dimension(start, length, gap)
        local avail = length - gap
        if avail < 2 then
            gap = math.max(0, length - 2)
            avail = length - gap
        end
        local first = math.floor(avail / 2)
        if first < 1 then first = 1 end
        local second = length - first - gap
        if second < 1 then
            gap = math.max(0, length - 2)
            first = math.max(1, math.floor((length - gap) / 2))
            second = math.max(1, length - first - gap)
        end
        return first, second, start + first + gap
    end

    local function layout_frames(screen, count)
        local f = usable_frame(screen)
        count = tonumber(count) or 1
        if not valid_number(count) or count < 1 then count = 1 end
        count = math.floor(count)
        if count > 4 then count = 4 end
        if (f.w < 2 or f.h < 2) and count > 1 then
            local full = {}
            for i = 1, count do
                full[i] = hs.geometry.rect(f.x, f.y, f.w, f.h)
            end
            return full
        end
        local function stacked(lanes, vertical)
            local length = vertical and f.h or f.w
            local start = vertical and f.y or f.x
            local gap = split_gap(length, lanes, vertical and MIN_TILE_H or MIN_TILE_W)
            local avail = length - gap * (lanes - 1)
            local sizes, used = {}, 0
            for i = 1, lanes - 1 do
                sizes[i] = math.max(1, math.floor(avail / lanes))
                used = used + sizes[i]
            end
            sizes[lanes] = math.max(1, length - used - gap * (lanes - 1))
            local out, pos = {}, start
            for i = 1, lanes do
                if vertical then
                    out[i] = hs.geometry.rect(f.x, pos, f.w, sizes[i])
                else
                    out[i] = hs.geometry.rect(pos, f.y, sizes[i], f.h)
                end
                pos = pos + sizes[i] + gap
            end
            return out
        end
        -- Narrow/tall (e.g. a rotated laptop display) can be too narrow for two
        -- 400-point columns; a single column keeps every tile above the app's
        -- minimum width. The same applies to a very short/wide display in rows.
        if count == 2 and f.w < 2 * MIN_TILE_W and f.h >= 2 * MIN_TILE_H then
            return stacked(2, true)
        elseif count == 3 and f.w < 2 * MIN_TILE_W and f.h >= 3 * MIN_TILE_H then
            return stacked(3, true)
        elseif count == 3 and f.h < 2 * MIN_TILE_H and f.w >= 3 * MIN_TILE_W then
            return stacked(3, false)
        elseif count == 4 and f.w < 2 * MIN_TILE_W and f.h >= 4 * MIN_TILE_H then
            return stacked(4, true)
        elseif count == 4 and f.h < 2 * MIN_TILE_H and f.w >= 4 * MIN_TILE_W then
            return stacked(4, false)
        end
        local gap = layout_gap(f, count)
        local hw, rw, rx = split_dimension(f.x, f.w, gap)
        local hh, bh, by = split_dimension(f.y, f.h, gap)
        local lx, ty = f.x, f.y

        if count >= 4 then
            return {
                hs.geometry.rect(lx, ty, hw, hh),
                hs.geometry.rect(rx, ty, rw, hh),
                hs.geometry.rect(lx, by, hw, bh),
                hs.geometry.rect(rx, by, rw, bh),
            }
        elseif count == 3 then
            return {
                hs.geometry.rect(lx, ty, hw, f.h),
                hs.geometry.rect(rx, ty, rw, hh),
                hs.geometry.rect(rx, by, rw, bh),
            }
        elseif count == 2 then
            return {
                hs.geometry.rect(lx, ty, hw, f.h),
                hs.geometry.rect(rx, ty, rw, f.h),
            }
        end
        return { hs.geometry.rect(f.x, f.y, f.w, f.h) }
    end

    local function frames_equal(a, b, tol)
        if not valid_rect(a) or not valid_rect(b) then return false end
        tol = tonumber(tol) or 1
        return math.abs(a.x - b.x) <= tol and math.abs(a.y - b.y) <= tol
            and math.abs(a.w - b.w) <= tol and math.abs(a.h - b.h) <= tol
    end

    local function screen_uuid(screen)
        if not screen then return nil end
        local ok, uuid = pcall(function() return screen:getUUID() end)
        if ok and type(uuid) == "string" and uuid ~= "" then return uuid end
        return nil
    end

    local function all_screens()
        if not hs.screen then return {} end
        local ok, list = pcall(hs.screen.allScreens)
        if ok and type(list) == "table" then return list end
        return {}
    end

    local function screen_by_uuid(uuid)
        if type(uuid) ~= "string" or uuid == "" then return nil end
        for _, s in ipairs(all_screens()) do
            if screen_uuid(s) == uuid then return s end
        end
        if hs.screen then
            local ok, found = pcall(hs.screen.find, uuid)
            if ok and found then return found end
        end
        return nil
    end

    local function screen_for_frame(frame, prefer_uuid)
        local preferred = screen_by_uuid(prefer_uuid)
        if preferred then return preferred end
        if not valid_rect(frame) then
            return main_screen()
        end
        local best, best_area = nil, 0
        for _, s in ipairs(all_screens()) do
            local full = read_rect(s, "fullFrame") or read_rect(s, "frame")
            if full then
                local x1 = math.max(frame.x, full.x)
                local y1 = math.max(frame.y, full.y)
                local x2 = math.min(frame.x + frame.w, full.x + full.w)
                local y2 = math.min(frame.y + frame.h, full.y + full.h)
                if x2 > x1 and y2 > y1 then
                    local area = (x2 - x1) * (y2 - y1)
                    if area > best_area then best, best_area = s, area end
                end
            end
        end
        if best then return best end
        return main_screen()
    end

    local function screen_of_window(w)
        if w then
            local ok, s = pcall(function() return w:screen() end)
            if ok and s then return s end
            local okf, f = pcall(function() return w:frame() end)
            if okf and valid_rect(f) then
                local found = screen_for_frame(f)
                if found then return found end
            end
        end
        return main_screen()
    end

    local function clamp_rect(rect, bounds)
        local x, y, w, h = rect.x, rect.y, rect.w, rect.h
        if w > bounds.w then w = bounds.w end
        if h > bounds.h then h = bounds.h end
        if w < 1 then w = math.min(bounds.w, 1) end
        if h < 1 then h = math.min(bounds.h, 1) end
        if x < bounds.x then x = bounds.x end
        if y < bounds.y then y = bounds.y end
        if x + w > bounds.x + bounds.w then x = bounds.x + bounds.w - w end
        if y + h > bounds.y + bounds.h then y = bounds.y + bounds.h - h end
        return { x = x, y = y, w = w, h = h }
    end

    -- Keep a saved home frame unchanged while it already sits inside the usable
    -- area. If the display shrank, the menu bar/notch inset grew or the saved
    -- display is gone, clamp it inside the current usable area so restoring never
    -- parks a window off-screen or under the menu bar. The Dock is deliberately
    -- not excluded: it is only auto-hidden on tiled Spaces, not on the home one.
    local function fit_frame_to_screen(frame, screen, _strict_usable)
        if not valid_rect(frame) or not screen then return nil, false end
        local outer = read_rect(screen, "fullFrame") or read_rect(screen, "frame")
        if not outer then return nil, false end
        local bounds = usable_frame(screen)
        if not valid_rect(bounds) then bounds = outer end
        local fit = clamp_rect(frame, bounds)
        if not valid_rect(fit) then return nil, false end
        local changed = not frames_equal(fit, frame, 0.5)
        return fit, changed
    end

    local function describe_screen(screen)
        local u = usable_frame(screen)
        local okn, name = pcall(function() return screen:name() end)
        local okm, mode = pcall(function() return screen:currentMode() end)
        local scale = okm and type(mode) == "table" and valid_number(mode.scale) and mode.scale or nil
        return string.format("%s [%s] usable %gx%g at %g,%g%s",
            okn and tostring(name) or "screen", tostring(screen_uuid(screen) or "?"),
            u.w, u.h, u.x, u.y, scale and string.format(" scale %.2gx", scale) or "")
    end

    -- After the move, cached handles can still address the windows on the hidden
    -- desktop. Some apps refuse this until the switch finishes; never wait here.
    local function stage_frames(plan, handles)
        for _, p in ipairs(plan) do
            local w = handles[p.id]
            if w and p.want then
                local ok, frame = pcall(function() return w:frame() end)
                if not ok or not frame or not frames_equal(frame, p.want, 1) then
                    pcall(function() w:setFrame(p.want, 0) end)
                end
            end
        end
    end

    -- Retry as a group, not per window. Once a window settles, leave it alone
    -- even if the user starts working while the Dock is still clamping a sibling.
    local function settle_frames(plan, handles, restoring, timeout)
        local pending = {}
        for _, p in ipairs(plan) do if p.want then pending[p.id] = p.want end end
        local deadline = hs.timer.absoluteTime() + (tonumber(timeout) or (restoring and 1.5 or 3)) * 1e9
        local tolerance = restoring and 8 or (GAP < 2 and 0 or 1)
        local delay = 60
        -- Give the write that was just made (stage_frames or the previous pass)
        -- time to land before writing again: re-sending a frame every pass while
        -- the app is still applying the last one makes the window move in steps.
        local grace = 150
        local waited = 0
        while next(pending) do
            local refresh = false
            local rewrite = waited >= grace
            for id, want in pairs(pending) do
                local w = handles[id]
                local ok, frame = pcall(function() return w and w:frame() end)
                if not ok or not frame then
                    refresh = true
                elseif restoring and w:isMinimized() then
                    w:unminimize()
                elseif frames_equal(frame, want, tolerance) then
                    pending[id] = nil
                elseif rewrite then
                    w:setFrame(want, 0)
                end
            end
            if not next(pending) then return true end
            if hs.timer.absoluteTime() >= deadline then return false end
            sleep_ms(delay)
            if rewrite then waited = 0 end
            waited = waited + delay
            delay = math.min(200, delay + 40)
            if refresh then handles = target_handles() end
        end
        return true
    end

    -- ---- Space changes --------------------------------------------------------
    --
    -- Some apps ignore a frame written while their window sits on a Space that is
    -- not showing, so the Spaces entered after the first one are checked again
    -- when the user gets there. Returns how many windows were corrected.

    local function same_rect(a, b, tol)
        if type(a) ~= "table" or type(b) ~= "table" then return false end
        tol = tol or 0.5
        return valid_number(a.x) and valid_number(a.y) and valid_number(a.w)
            and valid_number(a.h) and math.abs(a.x - b.x) <= tol
            and math.abs(a.y - b.y) <= tol and math.abs(a.w - b.w) <= tol
            and math.abs(a.h - b.h) <= tol
    end

    local function screen_for_state(saved)
        local screen = screen_by_uuid(saved and saved.screen)
        if screen then return screen end
        return main_screen()
    end

    -- Recompute the target tile for every recorded window from the current
    -- screen's usable area. On the screen the session was created on this is a
    -- no-op; after a resolution change, rotation or display change it adapts the
    -- stored tiles to the new geometry before any frame is corrected.
    local function recompute_state_tiles(saved, screen)
        if not saved or type(saved.windows) ~= "table" or not screen then return 0 end
        local uuid = screen_uuid(screen)
        if uuid and saved.screen ~= uuid then saved.screen = uuid end
        local groups = {}
        for index, e in ipairs(saved.windows) do
            if type(e) == "table" then
                local g = e.target or 1
                groups[g] = groups[g] or {}
                groups[g][#groups[g] + 1] = {
                    entry = e,
                    order = tonumber(e.slot) or index,
                    index = index,
                }
            end
        end
        local zoom = state().zoom
        local changed = 0
        for _, items in pairs(groups) do
            table.sort(items, function(a, b)
                if a.order ~= b.order then return a.order < b.order end
                return a.index < b.index
            end)
            local frames = layout_frames(screen, #items)
            for i, item in ipairs(items) do
                local f = frames[i]
                if f then
                    local tile = { x = f.x, y = f.y, w = f.w, h = f.h }
                    if not same_rect(item.entry.tile, tile, 0.5) then
                        item.entry.tile = tile
                        changed = changed + 1
                    end
                    if zoom and zoom.id == item.entry.id then
                        zoom.frame = { x = f.x, y = f.y, w = f.w, h = f.h }
                    end
                else
                    log("layout: space group %s has %d windows, ignoring extra tile(s)",
                        tostring(item.entry.target or 1), #items)
                end
            end
        end
        if changed > 0 then
            log("layout: screen %s, recomputed %d tile frame(s)",
                describe_screen(screen), changed)
        end
        return changed
    end

    local function fix_frames_on(sid)
        local st = state()
        if st.job or st.armed or st.hold_timer then return 0 end
        local saved = read_state()
        if not saved or saved.pending then return 0 end
        local ok, current = pcall(hs.spaces.focusedSpace)
        if not ok or current ~= sid then return 0 end
        local screen = screen_for_state(saved)
        if not screen then return 0 end
        if recompute_state_tiles(saved, screen) > 0 then
            write_state(saved)
        end
        local handles = target_handles()
        local fixed = 0
        for _, e in ipairs(saved.windows or {}) do
            if valid_rect(e.tile) and saved.spaces[e.target or 1] == sid
                and not (st.zoom and st.zoom.id == e.id) then
                local w = handles[e.id]
                local okFrame, frame = pcall(function() return w and w:frame() end)
                if okFrame and frame and not frames_equal(frame, e.tile, 1) then
                    local want = hs.geometry.rect(e.tile.x, e.tile.y, e.tile.w, e.tile.h)
                    if pcall(function() w:setFrame(want, 0) end) then
                        fixed = fixed + 1
                        log("space %s: window %d repositioned", tostring(sid), e.id)
                    end
                end
            end
        end
        return fixed
    end

    -- A hover-zoomed window fills the usable area instead of its tile. When the
    -- screen geometry changes it must be refitted too, or it stays at the old
    -- display's full-screen rect while its recorded tile frame already moved.
    local function fix_zoom_frame(screen, sid)
        local st = state()
        local zoom = st.zoom
        if not zoom or zoom.space ~= sid then return 0 end
        if st.job or st.armed or st.hold_timer then return 0 end
        local saved = read_state()
        if not saved or saved.pending then return 0 end
        local target = usable_frame(screen)
        if not valid_rect(target) then return 0 end
        local w = target_handles()[zoom.id]
        if not w then return 0 end
        local ok, frame = pcall(function() return w:frame() end)
        if not ok or not frame or frames_equal(frame, target, 1) then return 0 end
        if pcall(function()
            w:setFrame(hs.geometry.rect(target.x, target.y, target.w, target.h), 0)
        end) then
            log("screen change: zoomed window %d refitted to the tiled area", zoom.id)
            return 1
        end
        return 0
    end

    -- A screen parameter change (resolution/rotation/arrangement) keeps the same
    -- screen UUID; recompute the stored tiles so the next frame check, or the
    -- Space already showing, uses the new size instead of stale coordinates.
    local function refresh_layout()
        local st = state()
        if st.job or st.armed or st.hold_timer then return end
        local saved = read_state()
        if not saved or saved.pending then return end
        local screen = screen_for_state(saved)
        if not screen then return end
        if recompute_state_tiles(saved, screen) > 0 then
            write_state(saved)
        end
        local ok, current = pcall(hs.spaces.focusedSpace)
        if not ok or not current then return end
        for _, sid in ipairs(saved.spaces or {}) do
            if sid == current then
                fix_zoom_frame(screen, current)
                fix_frames_on(current)
                return
            end
        end
    end

    -- Coalesce the burst of notifications macOS sends while a display changes
    -- mode or a monitor is connected/disconnected.
    local function on_screen_change()
        local st = state()
        if st.screen_refresh_timer then st.screen_refresh_timer:stop() end
        local timer
        timer = hs.timer.doAfter(0.8, function()
            if state().screen_refresh_timer == timer then
                state().screen_refresh_timer = nil
            end
            local ok, err = xpcall(refresh_layout, debug.traceback)
            if not ok then log("screen change failed: %s", tostring(err)) end
        end)
        st.screen_refresh_timer = timer
    end

    local function schedule_frame_fix(sid)
        local st = state()
        if st.fix_timer then st.fix_timer:stop() end
        -- The switch animation must be over before a frame sticks, and a window
        -- that needed a nudge may only accept it on a later pass. Keep checking
        -- until every window on the Space reads back at its tile, so a frame
        -- that landed clamped is corrected as soon as the desktop has settled.
        local delays = { 0.35, 0.35, 0.6, 1.0 }
        local function pass(i)
            st.fix_timer = hs.timer.doAfter(delays[i], function()
                st.fix_timer = nil
                local live = state()
                if live.job or live.armed or live.hold_timer then return end
                local ok, current = pcall(hs.spaces.focusedSpace)
                if not ok or current ~= sid then return end
                if fix_frames_on(sid) > 0 and delays[i + 1] then
                    pass(i + 1)
                end
            end)
        end
        pass(1)
    end

    return {
        usable_frame = usable_frame,
        layout_frames = layout_frames,
        frames_equal = frames_equal,
        screen_uuid = screen_uuid,
        screen_by_uuid = screen_by_uuid,
        screen_for_frame = screen_for_frame,
        screen_for_state = screen_for_state,
        screen_of_window = screen_of_window,
        fit_frame_to_screen = fit_frame_to_screen,
        describe_screen = describe_screen,
        stage_frames = stage_frames,
        settle_frames = settle_frames,
        fix_frames_on = fix_frames_on,
        refresh_layout = refresh_layout,
        on_screen_change = on_screen_change,
        schedule_frame_fix = schedule_frame_fix,
    }
end

return M
