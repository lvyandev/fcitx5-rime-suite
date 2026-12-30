-- 上屏历史回溯共享存储（保留最近 5 条，dTh 随时唤回）
local M = {
    items = {},
    loaded = false,
    max_items = 5,
}

local function hist_path()
    local ok, dir = pcall(function() return rime_api:get_user_data_dir() end)
    if ok and dir and #dir > 0 then
        return dir .. "/commit_history.dat"
    end
    return nil
end

function M.load()
    if M.loaded then return end
    M.loaded = true
    local p = hist_path()
    if not p then return end
    pcall(function()
        local f = io.open(p, "r")
        if not f then return end
        for line in f:lines() do
            local s = line:gsub("\\n", "\n")
            if #s > 0 and #M.items < M.max_items then
                table.insert(M.items, s)
            end
        end
        f:close()
    end)
end

function M.save()
    local p = hist_path()
    if not p then return end
    pcall(function()
        local f = io.open(p, "w")
        if not f then return end
        for _, s in ipairs(M.items) do
            f:write((s:gsub("\n", "\\n")) .. "\n")
        end
        f:close()
    end)
end

function M.push(text)
    if not text or #text < 2 then return end
    -- 忽略单标点与纯空格
    if text:match("^%s+$") then return end
    -- 去重后插到最前
    for i = #M.items, 1, -1 do
        if M.items[i] == text then
            table.remove(M.items, i)
        end
    end
    table.insert(M.items, 1, text)
    while #M.items > M.max_items do
        table.remove(M.items)
    end
    M.save()
end

return M
