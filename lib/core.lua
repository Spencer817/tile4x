local M = {}

function M.new(module_dir)
    local HOME = os.getenv("HOME")
    local MODULE_DIR = module_dir or (HOME .. "/.hammerspoon/tile4x")
    local SPACECTL = MODULE_DIR .. "/spacectl"
    local COUNTDOWN = MODULE_DIR .. "/countdown"

    local STATE_DIR = HOME .. "/Library/Application Support/tile4x"
    local LOG_DIR = HOME .. "/Library/Logs/tile4x"
    local STATE_FILE = STATE_DIR .. "/state.json"
    local MEMORY_FILE = STATE_DIR .. "/memory.json"
    local LOG_FILE = LOG_DIR .. "/tile4x.log"
    local LOG_MAX_BYTES = 200 * 1024

    local DEFAULTS = {
        apps = { "com.todesktop.230313mzl4w4u92" },
        hold_seconds = 1.5,
        gap = 4,
        hotkey = { mods = { "cmd", "shift" }, key = "x" },
        zoom_hotkey = { mods = { "alt" }, key = "x" },
        tile_zoom_level = -2,
        home_zoom_level = 0,
    }

    local config = {}
    for k, v in pairs(DEFAULTS) do config[k] = v end
    do
        local configPath = MODULE_DIR .. "/config.lua"
        local probe = io.open(configPath, "r")
        if probe then
            probe:close()
            local ok, user = pcall(dofile, configPath)
            if ok and type(user) == "table" then
                for k, v in pairs(user) do config[k] = v end
            else
                print("[tile4x] config.lua ignored: " .. tostring(user))
            end
        end
    end

    local HOLD_SECONDS = tonumber(config.hold_seconds) or DEFAULTS.hold_seconds
    local GAP = tonumber(config.gap) or DEFAULTS.gap
    local APP_BUNDLES = (type(config.apps) == "table" and #config.apps > 0) and config.apps or DEFAULTS.apps
    local HOTKEY = type(config.hotkey) == "table" and config.hotkey or DEFAULTS.hotkey
    local ZOOM = type(config.zoom_hotkey) == "table" and config.zoom_hotkey or DEFAULTS.zoom_hotkey
    local function zoom_level(value, fallback)
        return math.max(-5, math.min(5, math.floor((tonumber(value) or fallback) + 0.5)))
    end
    local TILE_ZOOM_LEVEL = zoom_level(config.tile_zoom_level, DEFAULTS.tile_zoom_level)
    local HOME_ZOOM_LEVEL = zoom_level(config.home_zoom_level, DEFAULTS.home_zoom_level)

    local function state()
        if type(_G.__tile4x) ~= "table" then _G.__tile4x = {} end
        return _G.__tile4x
    end

    -- Keep only the newest half once the log passes LOG_MAX_BYTES.
    local function trim_log()
        local f = io.open(LOG_FILE, "r")
        if not f then return end
        local size = f:seek("end") or 0
        if size <= LOG_MAX_BYTES then
            f:close()
            return
        end
        f:seek("set", size - math.floor(LOG_MAX_BYTES / 2))
        local tail = (f:read("*a") or ""):gsub("^[^\n]*\n", "")
        f:close()
        local w = io.open(LOG_FILE, "w")
        if w then
            w:write(tail)
            w:close()
        end
    end

    local function log(msg, ...)
        local line = "[tile4x] " .. string.format(msg, ...)
        print(line)
        trim_log()
        local f = io.open(LOG_FILE, "a")
        if f then
            f:write(os.date("%H:%M:%S ") .. line .. "\n")
            f:close()
        end
    end

    local function shell_quote(s)
        return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
    end

    -- Keep one operation (including recovery) alive across run-loop turns. A
    -- config restart in the same Lua VM must not race a half-finished move.
    --
    -- A job whose callback never comes back (a helper process that hangs, a timer
    -- that was stopped) would block every later long-press, so it is given up on
    -- after JOB_TIMEOUT: the coroutine is abandoned and a late callback returns at
    -- the `st.job ~= job` check instead of resuming a dead operation.
    local JOB_TIMEOUT = 90

    local function run(fn)
        local st = state()
        if st.job then return end
        local job = { thread = coroutine.create(fn) }
        st.job = job
        job.watchdog = hs.timer.doAfter(JOB_TIMEOUT, function()
            if st.job ~= job then return end
            log("operation timed out after %gs, giving up on it", JOB_TIMEOUT)
            st.job = nil
        end)
        function job.resume(...)
            if st.job ~= job then return end
            job.pending = nil
            local ok, err = coroutine.resume(job.thread, ...)
            if not ok or coroutine.status(job.thread) == "dead" then
                st.job = nil
                if job.watchdog then
                    job.watchdog:stop()
                    job.watchdog = nil
                end
                if not ok then log("operation failed: %s", tostring(err)) end
            end
        end
        job.resume()
    end

    local function sleep_ms(ms)
        local job = state().job
        job.pending = hs.timer.doAfter(ms / 1000, job.resume)
        coroutine.yield()
    end

    local function execute(path, args)
        local job = state().job
        job.pending = hs.task.new(path, job.resume, args)
        if not job.pending or not job.pending:start() then return -1, "", "无法启动 " .. path end
        return coroutine.yield()
    end

    local function spacectl(...)
        local rc, out, stderr = execute(SPACECTL, { ... })
        if rc ~= 0 then return nil, "spacectl failed: " .. tostring(stderr), rc end
        local decoded, err = hs.json.decode(out)
        if not decoded then return nil, "spacectl invalid JSON: " .. tostring(err) end
        return decoded
    end

    -- The Dock and Stage Manager are one global setting each, and they are written
    -- by helper processes that are started without waiting for them. Two quick
    -- Space switches can therefore start two writes that finish in the wrong
    -- order and leave the Dock in the state of the Space the user has already
    -- left. The wanted value is kept, and a write that finds a newer one waiting
    -- writes that one instead.
    local function write_global_setting(key, path, argv, label)
        local st = state()
        st[key .. "_want"] = argv
        -- One write at a time: a second request only replaces the wanted value,
        -- and the running write picks it up when it finishes.
        local running = st[key .. "_task"]
        if running and running:isRunning() then return end
        local function start()
            local want = st[key .. "_want"]
            if not want then return end
            local task
            task = hs.task.new(path, function(rc, _, stderr)
                if st[key .. "_task"] == task then st[key .. "_task"] = nil end
                if rc ~= 0 then log("%s failed: %s", label, tostring(stderr)) end
                -- A newer value arrived while this one was running: write it now.
                if st[key .. "_want"] ~= want then start() end
            end, want)
            st[key .. "_task"] = task
            if not task or not task:start() then log("cannot run %s", label) end
        end
        start()
    end

    -- Dock auto-hide is one global setting, so the tiled Space can only go
    -- Dock-free if it is switched on while that Space is showing and back to the
    -- user's own value everywhere else. Fire-and-forget: it is called from the
    -- Space watcher, outside any coroutine.
    local function set_dock_autohide(on)
        write_global_setting("dock", SPACECTL, { "dock-autohide", on and "on" or "off" }, "dock-autohide")
    end

    -- States written before this setting was tracked have no field; the Dock was
    -- visible on the home Space then.
    local function home_autohide(saved)
        return saved.dock_autohide == true
    end

    -- Stage Manager is one global setting too, and a tiled Space is only a 2x2
    -- grid without it: its left strip takes room and it regroups windows by app.
    -- Same treatment as the Dock — off on the tiled Spaces, the user's own value
    -- everywhere else. Fire-and-forget: it is called from the Space watcher,
    -- outside any coroutine. macOS applies the preference as soon as it is written.
    local function set_stage_manager(on)
        write_global_setting("stage", "/usr/bin/defaults",
            { "write", "com.apple.WindowManager", "GloballyEnabled", "-bool", on and "true" or "false" },
            "stage-manager")
    end

    -- Runs inside the job coroutine. A missing domain or key counts as off.
    local function read_stage_manager()
        local rc, out = execute("/usr/bin/defaults", { "read", "com.apple.WindowManager", "GloballyEnabled" })
        if rc ~= 0 then return false end
        return tostring(out):match("%d") == "1"
    end

    -- States written before this setting was tracked have no field; Stage Manager
    -- was off on the home Space then.
    local function home_stage_manager(saved)
        return saved.stage_manager == true
    end

    local function move_group(items, sid)
        if #items == 0 then return true end
        if #items == 1 then return spacectl("move", tostring(items[1].id), tostring(sid)) end
        local args = { "move-many", tostring(sid) }
        for _, item in ipairs(items) do args[#args + 1] = tostring(item.id) end
        local res, err, rc = spacectl(table.unpack(args))
        if rc ~= 2 then return res, err end
        -- A checkout may still have the single-window helper from before an update.
        for _, item in ipairs(items) do
            res, err = spacectl("move", tostring(item.id), tostring(sid))
            if not res then return nil, err end
        end
        return true
    end

    local function ensure_dirs()
        hs.execute("/bin/mkdir -p " .. shell_quote(STATE_DIR) .. " " .. shell_quote(LOG_DIR))
    end

    -- Earlier versions kept state.json and the log next to the module. Move them
    -- once, so upgrading does not strand windows that are tiled right now.
    local function migrate_legacy()
        local legacy = {
            { MODULE_DIR .. "/state.json", STATE_FILE },
            { MODULE_DIR .. "/tile4x.log", LOG_FILE },
        }
        for _, p in ipairs(legacy) do
            local dst = io.open(p[2], "r")
            if dst then
                dst:close()
            else
                local src = io.open(p[1], "r")
                if src then
                    src:close()
                    os.rename(p[1], p[2])
                end
            end
        end
    end

    return {
        MODULE_DIR = MODULE_DIR,
        SPACECTL = SPACECTL,
        COUNTDOWN = COUNTDOWN,
        STATE_DIR = STATE_DIR,
        LOG_DIR = LOG_DIR,
        STATE_FILE = STATE_FILE,
        MEMORY_FILE = MEMORY_FILE,
        LOG_FILE = LOG_FILE,
        DEFAULTS = DEFAULTS,
        HOLD_SECONDS = HOLD_SECONDS,
        GAP = GAP,
        APP_BUNDLES = APP_BUNDLES,
        HOTKEY = HOTKEY,
        ZOOM = ZOOM,
        TILE_ZOOM_LEVEL = TILE_ZOOM_LEVEL,
        HOME_ZOOM_LEVEL = HOME_ZOOM_LEVEL,
        state = state,
        log = log,
        shell_quote = shell_quote,
        run = run,
        sleep_ms = sleep_ms,
        execute = execute,
        spacectl = spacectl,
        set_dock_autohide = set_dock_autohide,
        home_autohide = home_autohide,
        set_stage_manager = set_stage_manager,
        read_stage_manager = read_stage_manager,
        home_stage_manager = home_stage_manager,
        move_group = move_group,
        ensure_dirs = ensure_dirs,
        migrate_legacy = migrate_legacy,
    }
end

return M
