local M = {}

function M.new(core, store)
    local APP_BUNDLES = core.APP_BUNDLES
    local spacectl = core.spacectl
    local log = core.log
    local read_memory = store.read_memory

    -- ---- window collection ----------------------------------------------------

    -- Keep live AX handles separate from the serializable recovery data.
    -- The second value is how many apps answered, so a moment with no handles can be
    -- told apart from a moment with no app: Cursor occasionally answers AX with no
    -- windows at all while it is redrawing, and that is not a reason to forget the
    -- window a zoom is in the middle of.
    local function target_handles()
        local handles, apps = {}, 0
        for _, b in ipairs(APP_BUNDLES) do
            for _, app in ipairs(hs.application.applicationsForBundleID(b)) do
                apps = apps + 1
                local ok, list = pcall(function() return app:allWindows() end)
                if ok and type(list) == "table" then
                    for _, w in ipairs(list) do
                        local id = w:id()
                        if id then handles[id] = w end
                    end
                end
            end
        end
        return handles, apps
    end

    local function position_less(a, b)
        local fa, fb = a.frame, b.frame
        if math.abs(fa.y - fb.y) > 40 then return fa.y < fb.y end
        return fa.x < fb.x
    end

    -- What a window is called in the memory. Cursor titles read "<file> — <project>"
    -- and the file changes as the user works while the project does not, so the
    -- project part is the stable name: a window must not lose its identity because
    -- the user opened another file in it.
    local function window_key(title)
        if type(title) ~= "string" then return nil end
        local t = title:gsub("^%s+", ""):gsub("%s+$", "")
        if t == "" then return nil end
        local project = t:match("^.*—%s*(.+)$") or t:match("^.*–%s*(.+)$") or t:match("^.*%s%-%s(.+)$")
        return project or t
    end

    -- Normal windows of the configured apps on the current Space, top-left to
    -- bottom-right.
    --
    -- hs.window.allWindows() also returns helper windows (tiny or off-layer
    -- surfaces). One of those once took a slot: it could not be placed, tile()
    -- spun for 20 s and a real editor window was left behind. So a window only
    -- counts if spacectl lists it too (layer 0, at least 100x100) and it sits on
    -- the current Space alone.
    local function collect_target_windows(current)
        local list = assert(spacectl("windows"))
        local handles = target_handles()
        local out = {}
        for _, sw in ipairs(list) do
            local w = handles[sw.id]
            if w and #sw.spaces == 1 and sw.spaces[1] == current and not sw.fullscreen and w:isStandard()
                and not w:isMinimized() and not w:isFullScreen() then
                local f = w:frame()
                -- Title and bundle id identify the window across app restarts, which
                -- its window id does not: they are what the memory is keyed on.
                local okTitle, title = pcall(function() return w:title() end)
                local bundle
                local okApp, app = pcall(function() return w:application() end)
                if okApp and app then
                    local okBundle, b = pcall(function() return app:bundleID() end)
                    if okBundle then bundle = b end
                end
                out[#out + 1] = {
                    id = sw.id,
                    space = current,
                    frame = { x = f.x, y = f.y, w = f.w, h = f.h },
                    title = (okTitle and title) or nil,
                    key = window_key(okTitle and title or nil),
                    app = bundle,
                }
            end
        end
        table.sort(out, position_less)
        return out, handles
    end

    -- Every tiled-app window on any Space, with the Space it currently sits on.
    -- Used when a new window is opened during a tiled session: the window may
    -- have been created on the home Space or on a tiled one, and either way its
    -- current Space and frame are what the recovery record is built from.
    local function collect_all_target_windows()
        local list = assert(spacectl("windows"))
        local handles = target_handles()
        local out = {}
        for _, sw in ipairs(list) do
            local w = handles[sw.id]
            local usable = false
            if w then
                local okState, state = pcall(function()
                    return w:isStandard() and not w:isMinimized() and not w:isFullScreen()
                end)
                usable = okState and state and true or false
            end
            if usable and type(sw.spaces) == "table" and #sw.spaces == 1 and not sw.fullscreen then
                local okFrame, f = pcall(function() return w:frame() end)
                if okFrame and type(f) == "table" then
                    local okTitle, title = pcall(function() return w:title() end)
                    local bundle
                    local okApp, app = pcall(function() return w:application() end)
                    if okApp and app then
                        local okBundle, b = pcall(function() return app:bundleID() end)
                        if okBundle then bundle = b end
                    end
                    out[#out + 1] = {
                        id = sw.id,
                        space = sw.spaces[1],
                        frame = { x = f.x, y = f.y, w = f.w, h = f.h },
                        title = (okTitle and title) or nil,
                        key = window_key(okTitle and title or nil),
                        app = bundle,
                    }
                end
            end
        end
        table.sort(out, position_less)
        return out, handles
    end

    -- Front-to-back order of the window list, i.e. most recently used first.
    local function recency_ranks()
        local ranks = {}
        local ok, ordered = pcall(hs.window.orderedWindows)
        if not ok or type(ordered) ~= "table" then return ranks end
        for i, w in ipairs(ordered) do
            local okId, id = pcall(function() return w:id() end)
            if okId and id and ranks[id] == nil then ranks[id] = i end
        end
        return ranks
    end

    -- Put every window of the groups into the slot it had the last time the tiling
    -- ran, so a tiling that follows an app restart comes out the way the last one
    -- did. `layout` is the memory's list of { key, title, app, target, slot }: what
    -- it does not cover (a window that is new, a group whose size changed) takes
    -- the slots that are left, in the order the ranking gave those windows.
    local function place_by_memory(ranked, groups, kept, layout)
        if type(layout) ~= "table" or #layout == 0 then
            for _, group in ipairs(groups) do table.sort(group, position_less) end
            return
        end
        local slots = {}
        for g, group in ipairs(groups) do
            slots[g] = {}
            for i = 1, #group do slots[g][i] = false end
        end
        local rest, placed = {}, 0
        -- A window is matched by its whole title first, so two windows of the same
        -- project keep the slots they had, and by the project alone after that.
        for _, exact in ipairs({ true, false }) do
            for _, e in ipairs(ranked) do
                if e ~= kept and not e.slot_taken then
                    local pick
                    for i, r in ipairs(layout) do
                        if not r.used and type(r.key) == "string" and r.key == e.key
                            and (not r.app or r.app == e.app)
                            and (not exact or r.title == e.title) then
                            pick = i
                            break
                        end
                    end
                    local r = pick and layout[pick]
                    if r and slots[r.target] and slots[r.target][r.slot] == false then
                        slots[r.target][r.slot] = e
                        r.used = true
                        e.slot_taken = true
                        placed = placed + 1
                    end
                end
            end
        end
        for _, e in ipairs(ranked) do
            if e ~= kept and not e.slot_taken then rest[#rest + 1] = e end
        end
        local filled = {}
        for g, group in ipairs(groups) do
            filled[g] = {}
            for i = 1, #group do
                local e = slots[g][i]
                if e == false then e = table.remove(rest, 1) end
                if e then filled[g][#filled[g] + 1] = e end
            end
        end
        for g, list in ipairs(filled) do groups[g] = list end
        for _, e in ipairs(rest) do
            local last = groups[#groups]
            if last then last[#last + 1] = e end
        end
        log("group: %d window(s) took the slot they had last time", placed)
    end

    -- Split the windows over the Spaces to create: four per Space, most recently
    -- used first, plus one more Space for a remainder of two or three. A remainder
    -- of one is the least recently used window and is returned as `kept`, which
    -- never moves. Every group is re-sorted by position so a window does not jump
    -- across its grid.
    --
    -- Which window is `kept` is remembered across app restarts. Window ids are
    -- handed out per process, so after the app restarts the front-to-back order is
    -- whatever the new windows happen to be in, and the window that stayed on the
    -- home Space last time would otherwise change with it. The slots the windows
    -- sat in are remembered for the same reason: without them a restart shuffles
    -- the whole grid.
    local function plan_groups(entries)
        local ranks = recency_ranks()
        local ranked = {}
        for _, e in ipairs(entries) do
            e.rank = ranks[e.id] or math.huge
            ranked[#ranked + 1] = e
        end
        table.sort(ranked, function(a, b)
            if a.rank ~= b.rank then return a.rank < b.rank end
            return position_less(a, b)
        end)

        local n = #ranked
        local memory = read_memory()
        if n > 4 and n % 4 == 1 then
            local want = memory.kept
            if type(want) == "table" and want.key then
                for i = 1, n - 1 do
                    local e = ranked[i]
                    if e.key == want.key and (not want.app or e.app == want.app) then
                        table.remove(ranked, i)
                        ranked[n] = e
                        log("group: %s stays on the home space as last time", tostring(e.key))
                        break
                    end
                end
            end
        end

        local groups, kept = {}, nil
        local from = 1
        if #ranked <= 4 then
            groups[1] = { table.unpack(ranked, 1, #ranked) }
        else
            local full = math.floor(#ranked / 4)
            for g = 1, full do
                groups[g] = { table.unpack(ranked, from, from + 3) }
                from = from + 4
            end
            local rest = #ranked - from + 1
            if rest == 1 then
                kept = ranked[from]
            elseif rest >= 2 then
                groups[full + 1] = { table.unpack(ranked, from, #ranked) }
            end
        end
        place_by_memory(ranked, groups, kept, memory.layout)
        return groups, kept
    end

    return {
        target_handles = target_handles,
        position_less = position_less,
        window_key = window_key,
        collect_target_windows = collect_target_windows,
        collect_all_target_windows = collect_all_target_windows,
        recency_ranks = recency_ranks,
        place_by_memory = place_by_memory,
        plan_groups = plan_groups,
    }
end

return M
