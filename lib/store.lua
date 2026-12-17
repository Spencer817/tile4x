local M = {}

function M.new(core)
    local STATE_FILE = core.STATE_FILE
    local MEMORY_FILE = core.MEMORY_FILE
    local log = core.log

    local function read_state()
        local f = io.open(STATE_FILE, "r")
        if not f then return nil end
        local text = f:read("*a")
        f:close()
        if not text or text == "" then return nil end
        -- A truncated or corrupt file must not throw: read_state runs inside the
        -- event tap, where an error would get the tap disabled.
        local ok, decoded = pcall(hs.json.decode, text)
        if not ok or type(decoded) ~= "table" or not decoded.windows then
            log("read_state: %s is not usable (%s)", STATE_FILE, tostring(decoded))
            return nil
        end
        -- A session written before multi-Space tiling recorded one Space.
        if type(decoded.spaces) ~= "table" then
            if not decoded.space then return nil end
            decoded.spaces = { decoded.space }
        elseif #decoded.spaces == 0 and not decoded.pending then
            -- The pending state is written before the first Space is created, so
            -- an empty list is a real state there: a reload in between must roll
            -- back rather than drop it.
            return nil
        end
        decoded.space = nil
        return decoded
    end

    -- Write beside the target and rename over it: a crash or a full disk in the
    -- middle of the write must not leave a truncated file behind. A half-written
    -- state.json would strand the tiled windows with nothing to restore them from.
    local function write_atomic(path, text)
        local tmp = path .. ".tmp"
        local f = io.open(tmp, "w")
        if not f then
            log("cannot open %s", tmp)
            return false
        end
        f:write(text)
        f:close()
        if not os.rename(tmp, path) then
            log("cannot replace %s", path)
            os.remove(tmp)
            return false
        end
        return true
    end

    local function write_state(state)
        local ok, encoded = pcall(hs.json.encode, state)
        if not ok or not encoded then
            log("write_state: encode failed (%s)", tostring(encoded))
            return false
        end
        return write_atomic(STATE_FILE, encoded)
    end

    local function clear_state()
        os.remove(STATE_FILE)
    end

    -- What the last tiling decided, kept across app restarts. Window ids are
    -- handed out per process, so after the app restarts its windows come back with
    -- ids and a front-to-back order that have nothing to do with the previous run.
    -- Titles are stable, so they are what the memory is keyed on.
    local function read_memory()
        local f = io.open(MEMORY_FILE, "r")
        if not f then return {} end
        local text = f:read("*a")
        f:close()
        if not text or text == "" then return {} end
        local ok, decoded = pcall(hs.json.decode, text)
        if not ok or type(decoded) ~= "table" then return {} end
        return decoded
    end

    local function write_memory(memory)
        local ok, encoded = pcall(hs.json.encode, memory)
        if not ok or not encoded then
            log("write_memory: encode failed (%s)", tostring(encoded))
            return false
        end
        return write_atomic(MEMORY_FILE, encoded)
    end

    -- The frame a window holds in the tiling, as written at enter time. A zoom that
    -- lost its own record still has this to put the window back on.
    local function tile_frame_of(id)
        local saved = read_state()
        if not saved or type(saved.windows) ~= "table" then return nil end
        for _, e in ipairs(saved.windows) do
            if e.id == id and type(e.tile) == "table" and type(e.tile.w) == "number" then
                return e.tile
            end
        end
        return nil
    end

    return {
        read_state = read_state,
        write_atomic = write_atomic,
        write_state = write_state,
        clear_state = clear_state,
        read_memory = read_memory,
        write_memory = write_memory,
        tile_frame_of = tile_frame_of,
    }
end

return M
