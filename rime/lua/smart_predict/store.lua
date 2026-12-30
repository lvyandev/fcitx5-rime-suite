-- 智能下一词联想个人自学习存储（三端经 WebDAV 跨端同步 next_word_user.dat）
local M = {}

M.data = {} -- prev -> { { word = ..., count = ..., ts = ... }, ... }
M.loaded = false
M.last_commit = ""
M.last_commit_ts = 0
M.max_keys = 500
M.max_per_key = 6

local function data_path()
    local dir = rime_api and rime_api.get_user_data_dir and rime_api:get_user_data_dir() or "."
    return dir .. "/next_word_user.dat"
end

local function is_valid_token(s)
    if not s or #s == 0 or #s > 24 then return false end
    -- Skip pure ASCII punctuation/digits or strings with tabs/newlines
    if s:find("[\t\r\n]") then return false end
    if s:match("^[0-9%p%s]+$") then return false end
    -- Must contain at least one CJK char or ASCII letter
    if not (s:find("[\228-\233][\128-\191][\128-\191]") or s:find("[A-Za-z]")) then
        return false
    end
    return true
end

function M.load()
    if M.loaded then return end
    M.loaded = true
    M.data = {}
    local f = io.open(data_path(), "r")
    if not f then return end
    for line in f:lines() do
        local prev, nxt, cnt, ts = line:match("^([^\t]+)\t([^\t]+)\t(%d+)\t?(%d*)$")
        if prev and nxt and cnt then
            local list = M.data[prev]
            if not list then
                list = {}
                M.data[prev] = list
            end
            list[#list + 1] = {
                word = nxt,
                count = tonumber(cnt) or 1,
                ts = tonumber(ts) or 0,
            }
        end
    end
    f:close()
    for _, list in pairs(M.data) do
        table.sort(list, function(a, b)
            if a.count ~= b.count then return a.count > b.count end
            return a.ts > b.ts
        end)
    end
end

function M.save()
    -- Trim keys if over limit (keep most active)
    local keys = {}
    for k, list in pairs(M.data) do
        local best = list[1]
        if best then
            keys[#keys + 1] = { k = k, score = best.count * 1000000 + best.ts }
        end
    end
    if #keys > M.max_keys then
        table.sort(keys, function(a, b) return a.score > b.score end)
        local keep = {}
        for i = 1, M.max_keys do
            keep[keys[i].k] = M.data[keys[i].k]
        end
        M.data = keep
    end

    local path = data_path()
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then return end
    for k, list in pairs(M.data) do
        for i = 1, math.min(#list, M.max_per_key) do
            local it = list[i]
            f:write(string.format("%s\t%s\t%d\t%d\n", k, it.word, it.count, it.ts))
        end
    end
    f:close()
    os.rename(tmp, path)
end

function M.learn(prev, nxt)
    M.load()
    if not is_valid_token(prev) or not is_valid_token(nxt) then return end
    if prev == nxt then return end
    local now = os.time()
    local list = M.data[prev]
    if not list then
        list = {}
        M.data[prev] = list
    end
    local found = false
    for _, it in ipairs(list) do
        if it.word == nxt then
            it.count = it.count + 1
            it.ts = now
            found = true
            break
        end
    end
    if not found then
        list[#list + 1] = { word = nxt, count = 1, ts = now }
    end
    table.sort(list, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return a.ts > b.ts
    end)
    while #list > M.max_per_key do
        table.remove(list)
    end
    pcall(M.save)
end

function M.lookup(prev)
    M.load()
    if not prev or #prev == 0 then return nil end
    local list = M.data[prev]
    if list and #list > 0 then
        return list
    end
    return nil
end

return M
