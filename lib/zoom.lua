local M = {}

function M.new(ctx)
    local core = ctx.core
    local store = ctx.store
    local windows = ctx.windows
    local layout = ctx.layout
    local fonts = ctx.fonts
    local state = core.state
    local log = core.log
    local SPACECTL = core.SPACECTL
    local shell_quote = core.shell_quote
    local read_state = store.read_state
    local tile_frame_of = store.tile_frame_of
    local target_handles = windows.target_handles
    local usable_frame = layout.usable_frame
    local frames_equal = layout.frames_equal
    local screen_of_window = layout.screen_of_window
    local set_zoom_level = fonts.set_zoom_level
    local TILE_ZOOM_LEVEL = core.TILE_ZOOM_LEVEL

    -- ---- hover zoom ------------------------------------------------------------
    --
    -- On the tiled Space, Option+X fills the window under the mouse with the whole
    -- tiled area and a second press puts it back where it was. The frame is set
    -- with a zero duration: Hammerspoon's stepped animation stutters on Electron
    -- windows, and the native zoom animation is not ours to speed up.
    --
    -- The tap itself only checks cheap things (the state file and the focused
    -- Space). Everything that needs accessibility calls runs from a timer, so the
    -- key press is never delayed and a slow call can never time the tap out. When
    -- the deferred check finds nothing to zoom, the key goes back to the app.

    local function valid_frame(f)
        return frames_equal(f, f, 0)
    end

    -- The pointer API differs between Hammerspoon builds: some expose
    -- hs.mouse.absolutePosition as a function, newer ones as a point property, and
    -- assigning a point to the old name turns it into a plain table that can only
    -- be read, not called. Go through whichever shape is loaded.
    local function mouse_position()
        local pos = hs.mouse.absolutePosition
        if type(pos) == "function" then
            local ok, p = pcall(pos)
            pos = ok and p or nil
        end
        if type(pos) == "table" and type(pos.x) == "number" and type(pos.y) == "number" then
            return hs.geometry.point(pos.x, pos.y)
        end
        return nil
    end

    local function set_mouse_position(pt)
        if type(hs.mouse.absolutePosition) == "function" then
            if pcall(hs.mouse.setAbsolutePosition, pt) then return end
        end
        pcall(function() hs.mouse.absolutePosition = pt end)
        pcall(function()
            hs.eventtap.event.newMouseEvent(hs.eventtap.event.types.mouseMoved, pt):post()
        end)
    end

    -- The window under the pointer that lives on the tiled Space, or nil and the
    -- reason there is none: a press that does nothing is only diagnosable if the
    -- log says what the pointer was over.
    local function window_under_mouse(sid, handles)
        local pt = mouse_position()
        if not pt then return nil, "no pointer position" end
        local hits, seen, under = {}, 0, 0
        for id, w in pairs(handles) do
            seen = seen + 1
            local ok, f = pcall(function() return w:frame() end)
            if ok and f and pt.x >= f.x and pt.x < f.x + f.w and pt.y >= f.y and pt.y < f.y + f.h then
                under = under + 1
                local ok2, usable = pcall(function() return w:isStandard() and not w:isMinimized() end)
                local ok3, spaces = pcall(hs.spaces.windowSpaces, id)
                local here = false
                if ok3 and type(spaces) == "table" then
                    for _, s in ipairs(spaces) do if s == sid then here = true end end
                end
                if ok2 and usable and here then hits[#hits + 1] = w end
            end
        end
        if #hits == 0 then
            return nil, string.format(
                "no window under the pointer at %.0f,%.0f (%d of %d window(s) under it, space %s)",
                pt.x, pt.y, under, seen, tostring(sid)), seen == 0
        end
        if #hits == 1 then return hits[1] end
        -- Tiled windows do not overlap; only an overlap needs the frontmost one.
        for _, w in ipairs(hs.window.orderedWindows()) do
            for _, hit in ipairs(hits) do
                if hit:id() == w:id() then return hit end
            end
        end
        return hits[1]
    end

    -- The Space the hold gesture created, or nil when zoom must not act. The second
    -- value says why, for the log line a press that does nothing leaves behind.
    local function tiled_space()
        local st = state()
        -- A hold in flight owns the keyboard. An `armed` left over from a keyUp we
        -- never saw must not disable zoom until the next gesture clears it.
        if st.job then return nil, "a tiling job is running" end
        if st.hold_timer then return nil, "the hold gesture is in flight" end
        local saved = read_state()
        if not saved or saved.pending then return nil, "nothing is tiled" end
        local ok, sid = pcall(hs.spaces.focusedSpace)
        if not ok or not sid then return nil, "no focused Space" end
        for _, s in ipairs(saved.spaces) do
            if s == sid then return sid end
        end
        return nil, "the focused Space is not tiled"
    end

    -- Decide what the key press would do, without changing anything yet. The second
    -- value says why there is nothing to do, the third that the answer is worth
    -- asking again: Cursor sometimes reports no windows at all for a moment, and a
    -- plan built on that would throw away the zoom record it cannot see.
    local function zoom_plan(final)
        local st = state()
        local sid, why = tiled_space()
        if not sid then return nil, why end
        local handles, apps = target_handles()
        local count = 0
        for _ in pairs(handles) do count = count + 1 end
        if count == 0 then
            return nil, string.format("no window handles (%d app(s) answered)", apps), true
        end
        if st.zoom then
            local w = handles[st.zoom.id]
            if st.zoom.space == sid and w then
                local ok, f = pcall(function() return w:frame() end)
                -- A window that already sits on the frame it would be put back on
                -- never left it: the record is stale (the zoom state was lost), so
                -- the tiling is where it goes back to. Restoring the stale frame
                -- would leave the window filling the area with nothing to undo it.
                if ok and f and valid_frame(st.zoom.frame) and not frames_equal(f, st.zoom.frame, 2) then
                    return { restore = true, id = st.zoom.id, handle = w, frame = st.zoom.frame }
                end
                local tile = tile_frame_of(st.zoom.id)
                if valid_frame(tile) then
                    return { restore = true, id = st.zoom.id, handle = w, frame = tile }
                end
            elseif not final then
                return nil, string.format("the zoomed window %d is not among the %d window(s) seen",
                    st.zoom.id, count), true
            end
            st.zoom = nil
        end
        local w, why, again = window_under_mouse(sid, handles)
        if not w then return nil, why, again end
        local ok, f = pcall(function() return w:frame() end)
        if not ok or not f then return nil, "no frame for the window" end
        local screen = screen_of_window(w)
        local target = usable_frame(screen)
        -- A window that already fills the tiled area has nothing to zoom into, and
        -- recording it would leave a zoom that can never be undone. Its tile frame
        -- is where it belongs; a window whose tile is the whole area (a tiling of
        -- one) still zooms, because there the font is the whole point.
        if frames_equal(f, target, 2) then
            local tile = tile_frame_of(w:id())
            if valid_frame(tile) and not frames_equal(tile, target, 2) then
                return { restore = true, id = w:id(), handle = w, frame = tile }
            end
            if not tile then return nil, "the window already fills the tiled area" end
        end
        return { id = w:id(), handle = w, frame = f, target = target, space = sid }
    end

    -- Focusing is asynchronous and a keystroke only lands on the window we mean
    -- once it is frontmost. Poll fast and briefly: a window that is already
    -- frontmost answers on the first check, so the usual cost is nothing.
    local function when_focused(w, fn)
        local tries = 20
        local function check()
            local ok, focused = pcall(hs.window.focusedWindow)
            local ok2, fid = pcall(function() return focused and focused:id() end)
            local ok3, wid = pcall(function() return w:id() end)
            if ok and ok2 and ok3 and fid == wid then return fn(true) end
            tries = tries - 1
            if tries <= 0 then return fn(false) end
            hs.timer.doAfter(0.008, check)
        end
        check()
    end

    -- The tap swallowed the chord but nothing can be zoomed (no window under the
    -- mouse, or the window is gone): hand the key back to the app that would have
    -- had it.
    local function replay_zoom_key(down)
        if not down then return end
        local st = state()
        local app = hs.application.frontmostApplication()
        if not app then return end
        local types = hs.eventtap.event.types
        st.replaying = (st.replaying or 0) + 1
        down:post(app)
        down:copy():setType(types.keyUp):post(app)
        hs.timer.doAfter(0.2, function()
            st.replaying = math.max(0, (st.replaying or 1) - 1)
        end)
    end

    -- Cursor keeps the chat panel at a fixed width in page pixels, so a bigger
    -- window with the same font leaves the panel the same size: pulled wide in a
    -- tile, it looks narrow once the window fills the desktop. The width lives in
    -- Cursor's own layout and the only handle on it is the divider between the
    -- editor and the panel, so after a zoom that divider is dragged back to the
    -- share the panel had. The chat list on the panel's right is never touched.
    -- The dividers are found in the window's own picture by a helper process.
    -- Taking that picture can stall for many seconds while a Space switch or a
    -- redraw is in flight, and the zoom itself waits on the first reading, so
    -- every reading is capped: one that is this late is dropped and the window
    -- moves without it. A reading that waits for a redraw gets the helper's own
    -- timeout on top.
    local MEASURE_TIMEOUT = 0.4

    -- `wait` asks the helper to watch for a redraw; without it the reading is a
    -- plain one, and a plain reading of the bottom band is all this needs: the
    -- dividers run the whole height and the chat input row sits at the bottom.
    local function measure_edges(w, frame, wait, cb)
        local ok, id = pcall(function() return w:id() end)
        if not ok or not id then return cb(nil) end
        local args = { "panel-edge", tostring(id), tostring(frame.x), tostring(frame.y),
                       tostring(frame.w), tostring(frame.h) }
        if wait then
            args[#args + 1] = "wait"
            args[#args + 1] = string.format("%.1f", wait.from)
            args[#args + 1] = string.format("%.1f", wait.to)
            args[#args + 1] = string.format("%.1f", wait.tol)
            args[#args + 1] = string.format("%d", wait.timeout)
        else
            args[#args + 1] = "band"
        end
        local called = false
        local task, timer
        local function finish(res)
            if called then return end
            called = true
            if timer then timer:stop() timer = nil end
            cb(res)
        end
        -- Only one reading is ever wanted: a helper left over from an earlier
        -- zoom is stale by the time a new one starts.
        local st = state()
        if st.panel_task and pcall(function() return st.panel_task:isRunning() end)
            and st.panel_task:isRunning() then
            pcall(function() st.panel_task:terminate() end)
        end
        st.panel_task = nil
        task = hs.task.new(SPACECTL, function(rc, out)
            if state().panel_task == task then state().panel_task = nil end
            if rc ~= 0 then return finish(nil) end
            local okDecode, res = pcall(hs.json.decode, out or "")
            if not okDecode or type(res) ~= "table" or type(res.edges) ~= "table" then
                return finish(nil)
            end
            finish(res)
        end, args)
        if not task or not task:start() then return finish(nil) end
        st.panel_task = task
        timer = hs.timer.doAfter(
            wait and (wait.timeout / 1000 + MEASURE_TIMEOUT) or MEASURE_TIMEOUT,
            function()
                if called then return end
                log("zoom: panel reading timed out")
                if state().panel_task == task then state().panel_task = nil end
                pcall(function() task:terminate() end)
                finish(nil)
            end)
    end

    -- Where the chat box is, in points from the window's left edge: it runs from
    -- `chat` to `right`. The box is found by its input row, the wide band just
    -- above the status bar that only the chat box has: the lines on either side of
    -- that row are the box's own divider and the one that splits it from whatever
    -- sits next to it. A picture without that row is left alone rather than guessed
    -- at from the other lines: dragging the wrong one is what makes the chat list
    -- jump, and a box that cannot be found is not one whose share is worth keeping.
    -- The row also has to sit in the box the way a composer does: a few points in
    -- from each of the box's own dividers. A row that is hundreds of points in from
    -- the line on its left is not in a chat box at all — the divider that box was
    -- measured against was not in the picture, and the stretch back to the line
    -- before it takes the editor in as well.
    local function chat_layout(res)
        if type(res.width) ~= "number" then return nil end
        local edges = res.edges
        if type(edges) ~= "table" or #edges < 2 then return nil end
        local input = res.input
        if type(input) ~= "table" or type(input.x) ~= "number" or type(input.w) ~= "number" then
            return nil
        end
        local left, right, last
        for _, e in ipairs(edges) do
            if type(e.x) ~= "number" then return nil end
            -- Only lines that run the window's height are dividers; the short
            -- border around a focused composer is not one.
            if type(e.span) == "number" and e.span >= 0.6 then
                if e.x < input.x - 2 then left = e.x end
                if not right and e.x > input.x + input.w + 2 then right = e.x end
                last = e.x
            end
        end
        if not left or not right or right - left < 60 then return nil end
        local inset_l, inset_r = input.x - left, right - (input.x + input.w)
        if inset_l < 4 or inset_l > 40 or inset_r < 4 or inset_r > 40 then return nil end
        return { chat = left, right = right, width = right - left, last = last }
    end

    -- Hold the divider and slide it there: Cursor resizes only during a real drag.
    -- The pointer is put back where it was when the drag ends. A zoom that starts
    -- while a drag is in flight takes the window over, so the drag stops there:
    -- whatever was grabbed is let go of, and the button is never left down.
    local function drag_divider(from_x, to_x, y, seq, done)
        local types = hs.eventtap.event.types
        local back = mouse_position()
        local steps, gap = 3, 0.008
        local pressed, released, last_x = false, false, from_x
        local function post(t, x)
            hs.eventtap.event.newMouseEvent(t, hs.geometry.point(x, y)):post()
        end
        local function release()
            if released then return end
            released = true
            local st = state()
            if st.drag and st.drag.release == release then st.drag = nil end
            if pressed then post(types.leftMouseUp, last_x) end
            if back then set_mouse_position(back) end
        end
        -- The timers below are anonymous, so a config reload and Hammerspoon
        -- quitting both discard them without running their release. The button
        -- would then stay down at the HID layer, and WindowServer would treat every
        -- later real press as a continuation of this drag: clicks keep working,
        -- moving a window stops. Publishing the release lets both paths let go of
        -- the button from the outside.
        local st = state()
        if st.drag and st.drag.release then pcall(st.drag.release) end
        st.drag = { release = release }
        local function stale()
            return state().zoom_seq ~= seq
        end
        set_mouse_position(hs.geometry.point(from_x, y))
        post(types.mouseMoved, from_x)
        hs.timer.doAfter(gap, function()
            if stale() then return release() end
            pressed = true
            post(types.leftMouseDown, from_x)
            -- One drag that goes nowhere, so the grab is registered before the
            -- pointer leaves the divider's hit area.
            post(types.leftMouseDragged, from_x)
        end)
        for i = 1, steps do
            hs.timer.doAfter(gap * 2 + gap * i, function()
                last_x = from_x + (to_x - from_x) * i / steps
                if stale() then return release() end
                post(types.leftMouseDragged, last_x)
            end)
        end
        hs.timer.doAfter(gap * (steps + 3), function()
            local gone = stale()
            release()
            if gone then return end
            if done then done() end
        end)
    end

    -- Lets go of a drag whose timers were discarded before they could release, so
    -- the button never stays down at the HID layer across a reload or a quit.
    local function release_in_flight_drag()
        local st = state()
        local drag = st.drag
        if not drag then return end
        st.drag = nil
        pcall(drag.release)
    end

    -- Pictures taken while the window holds its new frame and Cursor redraws at
    -- the new zoom level: how long to wait between them, and for how long.
    local PANEL_POLL = 0.03
    local PANEL_WAIT = 1.0

    local function same_layout(a, b)
        if not a or not b then return false end
        return math.abs(a.chat - b.chat) <= 1 and math.abs(a.right - b.right) <= 1
            and math.abs(a.width - b.width) <= 1
    end

    -- Where to grab the divider: at the pointer's height when it is already over
    -- the window, so the drag does not also pull the pointer up or down.
    local function drag_y(f)
        local pt = mouse_position()
        if pt and pt.y >= f.y and pt.y < f.y + f.h then return math.floor(pt.y) end
        return f.y + math.floor(f.h / 2)
    end

    -- Once the window is at its new frame, wait for Cursor to draw the new zoom
    -- level, read where the chat panel's left divider sits then, and slide that
    -- divider so the editor/chat split keeps `share` of the window. The chat list
    -- on the panel's right is Cursor's own: it scales with the interface zoom, so
    -- preserving the box width instead lets the list push the divider right.
    --
    -- The result is read back once. Cursor clamps the divider at its narrowest
    -- and widest, and a target the current zoom level cannot reach must not be
    -- dragged at again: repeating the drag only warps the pointer and jitters the
    -- window for no change in layout.
    local function keep_panel_share(w, want, seq, started, layout0, before_w)
        local st = state()
        local share = layout0.chat / before_w
        local deadline = hs.timer.absoluteTime() + PANEL_WAIT * 1e9
        local last = nil

        local function slide(f, lay)
            local target = share * f.w
            local from_x = f.x + lay.chat
            local to_x = f.x + target
            if math.abs(from_x - to_x) < 4 then
                log("zoom: chat divider %d px, already in place", math.floor(target))
                return
            end
            drag_divider(from_x, to_x, drag_y(f), seq, function()
                log("zoom: chat divider in place after %d ms",
                    math.floor((hs.timer.absoluteTime() - started) / 1e6))
                hs.timer.doAfter(0.18, function()
                    if st.zoom_seq ~= seq then return end
                    local ok, f2 = pcall(function() return w:frame() end)
                    if not ok or not f2 then return end
                    measure_edges(w, f2, nil, function(res)
                        if st.zoom_seq ~= seq then return end
                        local lay2 = res and chat_layout(res)
                        if not lay2 then return end
                        local target2 = share * f2.w
                        local off = math.abs(lay2.chat - target2)
                        if off <= math.max(4, target2 * 0.02) then
                            log("zoom: chat divider %d px of %d kept",
                                math.floor(lay2.chat), math.floor(f2.w))
                        else
                            log("zoom: chat divider %d px, wanted %d; clamped",
                                math.floor(lay2.chat), math.floor(target2))
                        end
                    end)
                end)
            end)
        end

        local function poll()
            if st.zoom_seq ~= seq then return end
            local ok, f = pcall(function() return w:frame() end)
            if not ok or not f then return end
            if math.abs(f.w - want.w) > 1 or math.abs(f.x - want.x) > 1 then
                if hs.timer.absoluteTime() < deadline then hs.timer.doAfter(PANEL_POLL, poll) end
                return
            end
            measure_edges(w, f, nil, function(res)
                if st.zoom_seq ~= seq then return end
                local lay = res and chat_layout(res)
                local settled = lay and same_layout(lay, last)
                local moved = lay and math.abs(lay.chat - layout0.chat) > 3
                if settled and (moved or hs.timer.absoluteTime() >= deadline) then
                    slide(f, lay)
                elseif hs.timer.absoluteTime() < deadline then
                    if lay then last = lay end
                    hs.timer.doAfter(PANEL_POLL, poll)
                end
            end)
        end
        poll()
    end

    -- The chat box reading needs a window picture, and a Hammerspoon without
    -- Screen Recording gets black ones. The helper says so at once, and the answer
    -- does not change until the permission is granted and Hammerspoon restarted,
    -- so it is asked once.
    local function can_measure()
        local st = state()
        if st.can_measure == nil then
            local w = hs.window.focusedWindow()
            local f = nil
            if w then
                local ok, fr = pcall(function() return w:frame() end)
                if ok then f = fr end
            end
            st.can_measure = true
            if f and f.w >= 200 and f.h >= 120 then
                -- hs.execute returns the output first and the success flag second;
                -- reading the output as a status code made this always false.
                local out, ok = hs.execute(string.format("%s panel-edge %d %d %d %d %d band",
                    shell_quote(SPACECTL), w:id(), math.floor(f.x), math.floor(f.y),
                    math.floor(f.w), math.floor(f.h)))
                st.can_measure = ok == true and type(out) == "string" and out:find('"edges"', 1, true) ~= nil
            end
            log("screenshot: %s", st.can_measure and "reading available" or "no Screen Recording permission")
        end
        return st.can_measure
    end

    local function apply_zoom(plan)
        local st = state()
        if st.job then return end
        local started = hs.timer.absoluteTime()
        if st.zoom_timer then st.zoom_timer:stop() st.zoom_timer = nil end
        local w = plan.handle
        if not w then return end
        local want = plan.restore and plan.frame or plan.target
        local font = plan.restore and TILE_ZOOM_LEVEL or 0
        if plan.restore then
            st.zoom = nil
        else
            st.zoom = { id = plan.id, frame = plan.frame, space = plan.space }
        end
        -- A later press (or leave()) owns the window from here on.
        st.zoom_seq = (st.zoom_seq or 0) + 1
        local seq = st.zoom_seq
        local before, wid
        do
            local ok, f = pcall(function() return w:frame() end)
            if ok then before = f end
            local okid, id = pcall(function() return w:id() end)
            if okid then wid = id end
        end
        -- UI zoom Cursor is at for this window as far as tile4x set it; a window
        -- that was never zoomed is at the default, and one tile4x has no record of
        -- is only known to be somewhere.
        st.font = st.font or {}
        pcall(function() w:focus() end)

        -- Frame and font change in the same callback, once the focus has landed:
        -- resizing first and zooming the font later made the window lay out twice,
        -- which reads as two jumps. Waiting for the focus costs a few ms at most.
        local function place(focused, after)
            if not pcall(function() w:setFrame(want, 0) end) then return end
            local function finish(delivered)
                if delivered and wid then
                    -- A zoom reset by hand changes the font just as much as one of
                    -- our own keystrokes, so anything done mid-step is not recorded.
                    local target = wid
                    if st.font[target] == nil then
                        hs.timer.doAfter(0.4, function()
                            if st.zoom_seq ~= seq then return end
                            local ok, fw = pcall(hs.window.focusedWindow)
                            local ok2, fid = pcall(function() return fw and fw:id() end)
                            if ok and ok2 and fid == target then st.font[target] = font end
                        end)
                    else
                        st.font[target] = font
                    end
                end
                local suffix = ""
                if not focused then
                    suffix = ", window not focused"
                elseif not delivered then
                    suffix = ", font keys not delivered"
                end
                log("zoom: %s in %d ms (font %+d%s)", plan.restore and "out" or "in",
                    math.floor((hs.timer.absoluteTime() - started) / 1e6), font, suffix)
                -- One retry for a window that ignored the first request.
                st.zoom_timer = hs.timer.doAfter(0.12, function()
                    st.zoom_timer = nil
                    local ok, f = pcall(function() return w:frame() end)
                    if not ok or not f or frames_equal(f, want) then return end
                    pcall(function() w:setFrame(want, 0) end)
                    log("zoom: frame corrected")
                end)
                if after then after() end
            end
            if not focused then
                finish(false)
                return
            end
            if not set_zoom_level(w, font, function(ok)
                -- A newer zoom owns the window and its font record from here on.
                if st.zoom_seq ~= seq then return end
                finish(ok == true)
            end) then
                finish(false)
            end
        end

        when_focused(w, function(focused)
            if st.zoom_seq ~= seq then return end
            -- The chat box is measured before anything moves, and the divider
            -- follows once Cursor has drawn the new zoom. Without the focus the
            -- font keys would go to another window, so the box is left alone and
            -- the zoom behaves as it always has.
            --
            -- Without Screen Recording the picture never comes, so every zoom goes
            -- straight to the frame and font change.
            if not focused or not before or before.w <= 0 or not can_measure() then
                return place(focused)
            end
            measure_edges(w, before, nil, function(res)
                if st.zoom_seq ~= seq then return end
                local layout = res and chat_layout(res)
                if not layout then
                    log("zoom: chat box not found before the zoom%s", res and "" or " (no picture)")
                    return place(focused)
                end
                if layout.width < 60 or layout.width > before.w * 0.92 then
                    return place(focused)
                end
                layout.list = before.w - (layout.last or layout.right)
                place(focused, function()
                    if st.zoom_seq ~= seq then return end
                    keep_panel_share(w, want, seq, started, layout, before.w)
                end)
            end)
        end)
    end

    -- How often a plan may be asked for when the window list came back empty.
    local ZOOM_PLAN_TRIES = 4

    -- Runs from a timer, never from the tap: building a plan walks every window.
    -- A plan that failed only because Cursor reported no windows is asked again a
    -- moment later; the key is handed back to the app only once that is certain.
    local function start_zoom(down, attempt)
        local st = state()
        attempt = attempt or 1
        local plan, why, again
        if st.job then
            why = "a tiling job is running"
        else
            plan, why, again = zoom_plan(attempt >= ZOOM_PLAN_TRIES)
        end
        if not plan then
            if again and attempt < ZOOM_PLAN_TRIES then
                log("zoom: %s, asking again (%d/%d)", why, attempt, ZOOM_PLAN_TRIES)
                hs.timer.doAfter(0.12, function() start_zoom(down, attempt + 1) end)
                return
            end
            -- A press that does nothing is worth a line: it is the only way to tell
            -- a key that never reached the tap from one the tap let through.
            if why then log("zoom: key passed through (%s)", why) end
            replay_zoom_key(down)
            return
        end
        apply_zoom(plan)
    end

    return {
        tiled_space = tiled_space,
        replay_zoom_key = replay_zoom_key,
        release_in_flight_drag = release_in_flight_drag,
        start_zoom = start_zoom,
    }
end

return M
