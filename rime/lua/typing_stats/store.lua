-- 趣味打字战报共享状态存储（processor 与 translator 共用）
local M = {
    state = {
        day = "",
        day_chars = 0,
        day_commits = 0,
        month = "",
        month_chars = 0,
        total_chars = 0,
        total_commits = 0,
        dirty = 0,
        win_start = 0,
        win_chars = 0,
        last_ts = 0,
        last_cpm = 0,
        loaded = false,
    },
}

local function stats_path()
    local ok, dir = pcall(function() return rime_api:get_user_data_dir() end)
    if ok and dir and #dir > 0 then
        return dir .. "/typing_stats.dat"
    end
    return nil
end

function M.load()
    local state = M.state
    if state.loaded then return end
    state.loaded = true
    local p = stats_path()
    if not p then return end
    pcall(function()
        local f = io.open(p, "r")
        if not f then return end
        for line in f:lines() do
            local k, v = line:match("^([a-z_]+)=(.+)$")
            if k == "day" then state.day = v
            elseif k == "day_chars" then state.day_chars = tonumber(v) or 0
            elseif k == "day_commits" then state.day_commits = tonumber(v) or 0
            elseif k == "month" then state.month = v
            elseif k == "month_chars" then state.month_chars = tonumber(v) or 0
            elseif k == "total_chars" then state.total_chars = tonumber(v) or 0
            elseif k == "total_commits" then state.total_commits = tonumber(v) or 0
            elseif k == "last_cpm" then state.last_cpm = tonumber(v) or 0
            end
        end
        f:close()
    end)
end

function M.save()
    local state = M.state
    local p = stats_path()
    if not p then return end
    pcall(function()
        local f = io.open(p, "w")
        if not f then return end
        f:write(string.format(
            "day=%s\nday_chars=%d\nday_commits=%d\nmonth=%s\nmonth_chars=%d\ntotal_chars=%d\ntotal_commits=%d\nlast_cpm=%d\n",
            state.day, state.day_chars, state.day_commits,
            state.month, state.month_chars,
            state.total_chars, state.total_commits,
            state.last_cpm or 0
        ))
        f:close()
        state.dirty = 0
    end)
end

local function count_chars(s)
    local ok, n = pcall(utf8.len, s)
    if ok and n then return n end
    return #s
end

function M.rollover(now)
    local state = M.state
    local today = os.date("%Y-%m-%d", now)
    local ym = os.date("%Y-%m", now)
    if state.day ~= today then
        state.day = today
        state.day_chars = 0
        state.day_commits = 0
    end
    if state.month ~= ym then
        state.month = ym
        state.month_chars = 0
    end
end

function M.record_commit(text)
    if not text or #text == 0 then return end
    if text:find("^今日已输入") or text:find("^本月累计") then return end
    local n = count_chars(text)
    if n <= 0 then return end
    local state = M.state
    local now = os.time()
    M.rollover(now)
    state.day_chars = state.day_chars + n
    state.day_commits = state.day_commits + 1
    state.month_chars = state.month_chars + n
    state.total_chars = state.total_chars + n
    state.total_commits = state.total_commits + 1

    if state.last_ts == 0 or (now - state.last_ts) > 20 then
        state.win_start = now
        state.win_chars = n
    else
        state.win_chars = state.win_chars + n
        local dt = now - state.win_start
        if dt >= 3 then
            state.last_cpm = math.floor(state.win_chars * 60 / dt)
        end
    end
    state.last_ts = now

    state.dirty = state.dirty + 1
    if state.dirty >= 2 then
        M.save()
    end
end

return M
