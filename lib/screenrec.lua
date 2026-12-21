local M = {}

function M.new(ctx)
    local core = ctx.core
    local state = core.state
    local log = core.log
    local SPACECTL = core.SPACECTL
    local REFRESH_SECONDS = 24 * 60 * 60

    -- macOS has no permanent "Always Allow" for Screen Recording: the prompt is
    -- driven by replayd's approval dates, which replayd rewrites after every
    -- capture. Re-extend them on load and daily so a 30-day gap never brings
    -- the dialog back.
    local function refresh(initial)
        local st = state()
        local running = st.screenrec_task
        if running and running:isRunning() then return end
        local task
        task = hs.task.new(SPACECTL, function(rc, _, stderr)
            if st.screenrec_task == task then st.screenrec_task = nil end
            if rc == 0 then
                st.screenrec_blocked = nil
                if not st.screenrec_ok_logged then
                    st.screenrec_ok_logged = true
                    log("screen recording prompts: approval cache extended")
                end
                return
            end
            if rc == 4 then
                if not st.screenrec_blocked then
                    st.screenrec_blocked = true
                    log("screen recording prompts: grant Full Disk Access to Hammerspoon to stop the periodic prompt (System Settings > Privacy & Security > Full Disk Access)")
                end
                return
            end
            log("screen recording prompts: spacectl screen-allow failed (exit %d): %s",
                rc, (tostring(stderr or ""):gsub("%s+$", "")))
        end, { "screen-allow" })
        st.screenrec_task = task
        if not task or not task:start() then
            st.screenrec_task = nil
            if initial then log("screen recording prompts: cannot run spacectl screen-allow") end
        end
    end

    local function start()
        local st = state()
        if st.screenrec_timer then
            st.screenrec_timer:stop()
            st.screenrec_timer = nil
        end
        refresh(true)
        st.screenrec_timer = hs.timer.doEvery(REFRESH_SECONDS, function()
            refresh(false)
        end)
    end

    local function stop()
        local st = state()
        if st.screenrec_timer then
            st.screenrec_timer:stop()
            st.screenrec_timer = nil
        end
    end

    return {
        start = start,
        stop = stop,
    }
end

return M
