-- super_pin 共享状态存储（processor 与 filter 共用同一份内存表）
local M = {
    pinned = {},
    loaded = false,
}

local function pin_file_path()
    local ok, dir = pcall(function() return rime_api:get_user_data_dir() end)
    if ok and dir and #dir > 0 then
        return dir .. "/pinned_words.dat"
    end
    return nil
end

function M.load()
    if M.loaded then return end
    M.loaded = true
    local p = pin_file_path()
    if not p then return end
    pcall(function()
        local f = io.open(p, "r")
        if not f then return end
        for line in f:lines() do
            local code, word = line:match("^([^\t]+)\t(.+)$")
            if code and word then
                M.pinned[code] = word
            end
        end
        f:close()
    end)
end

function M.save()
    local p = pin_file_path()
    if not p then return end
    pcall(function()
        local f = io.open(p, "w")
        if not f then return end
        for code, word in pairs(M.pinned) do
            f:write(code .. "\t" .. word .. "\n")
        end
        f:close()
    end)
end

function M.get(code)
    if not code or #code == 0 then return nil end
    return M.pinned[code]
end

function M.toggle(code, word)
    if M.pinned[code] == word then
        M.pinned[code] = nil
    else
        M.pinned[code] = word
    end
    M.save()
end

return M
