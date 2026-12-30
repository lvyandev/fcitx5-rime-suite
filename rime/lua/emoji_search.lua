-- 三端 Emoji 中英文+拼音模糊搜索引擎（/em 或 /em/关键词 或 oem关键词）
-- 复用 lua/data/emoji_index.txt（1796 个 Emoji，支持中文、全拼、简拼、英文模糊检索）
local CACHE = nil

local function load_index()
    if CACHE then return CACHE end
    local list = {}
    local path = rime_api.get_user_data_dir() .. "/lua/data/emoji_index.txt"
    local f = io.open(path, "r")
    if f then
        for line in f:lines() do
            local s = line:match("[^\r\n]+")
            if s and #s > 0 and s:sub(1, 1) ~= "#" then
                local em, label, kws = s:match("^([^\t]+)\t([^\t]+)\t(.+)$")
                if em and label and kws then
                    list[#list + 1] = {
                        em = em,
                        label = label,
                        kws = " " .. kws:lower() .. " ",
                    }
                end
            end
        end
        f:close()
    end
    CACHE = list
    return list
end

local function translator(input, seg, env)
    local query = nil
    if input == "/em" or input == "/em/" or input == "oem" then
        query = ""
    elseif input:sub(1, 4) == "/em/" or input:sub(1, 4) == "/em." or input:sub(1, 4) == "/em?" then
        query = input:sub(5):lower()
    elseif input:sub(1, 3) == "/em" and #input > 3 then
        query = input:sub(4):lower()
    elseif input:sub(1, 3) == "oem" and #input > 3 then
        query = input:sub(4):lower()
    else
        return
    end

    local list = load_index()
    if #list == 0 then return end

    if query == "" then
        local limit = math.min(#list, 25)
        for i = 1, limit do
            local it = list[i]
            local comment = (i == 1) and (it.label .. " · 接拼音搜1796表情") or it.label
            local c = Candidate("emoji_search", seg.start, seg._end, it.em, comment)
            c.quality = 100000 - i
            yield(c)
        end
        return
    end

    local exact = {}
    local prefix = {}
    local substr = {}
    local q_tok = " " .. query .. " "
    local q_pre = " " .. query

    for _, it in ipairs(list) do
        if it.label:lower() == query or it.kws:find(q_tok, 1, true) then
            exact[#exact + 1] = it
        elseif it.kws:find(q_pre, 1, true) then
            prefix[#prefix + 1] = it
        elseif it.kws:find(query, 1, true) then
            substr[#substr + 1] = it
        end
    end

    local count = 0
    local function emit(arr)
        for _, it in ipairs(arr) do
            count = count + 1
            if count > 30 then return end
            local c = Candidate("emoji_search", seg.start, seg._end, it.em, it.label)
            c.quality = 100000 - count
            yield(c)
        end
    end
    emit(exact)
    emit(prefix)
    emit(substr)

    if count == 0 then
        local c = Candidate("emoji_search", seg.start, seg._end, "", "未找到匹配表情，试试 /em/xiao /em/xin /em/huo /em/ok")
        c.quality = 90000
        yield(c)
    end
end

return translator
