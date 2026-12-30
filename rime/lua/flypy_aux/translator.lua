-- 小鹤音形辅助码直筛引擎（独立子目录模块版 + 直接复用当前方案 double_pinyin_flypy.prism.bin）
-- 用法：打完双拼后敲 ` 立即显示每个候选的小鹤双形码，再敲 1~2 位形码直接筛字：
--   wo`   -> 我 [pd]、握 [ft]、窝 [bn]、卧 [ib]...
--   wo`f  -> 握 [ft]...
--   wo`ft -> 握 [ft]（1 键精准定位）
local AUX_CACHE = nil

local function load_aux_table()
    if AUX_CACHE then return AUX_CACHE end
    local tbl = {}
    local path = rime_api.get_user_data_dir() .. "/lua/aux_code/flypy_full.txt"
    local f = io.open(path, "r")
    if f then
        for line in f:lines() do
            local clean = line:match("[^\r\n]+")
            if clean then
                local ch, codes = clean:match("^([^=]+)=(.+)$")
                if ch and codes then
                    if tbl[ch] then
                        tbl[ch] = tbl[ch] .. " " .. codes
                    else
                        tbl[ch] = codes
                    end
                end
            end
        end
        f:close()
    end
    AUX_CACHE = tbl
    return tbl
end

local function char_matches(aux_table, ch, target)
    if not target or #target == 0 then return true end
    local codes = aux_table[ch]
    if not codes then return false end
    local tlen = #target
    for c in codes:gmatch("%S+") do
        if c:sub(1, tlen) == target then
            return true
        end
    end
    return false
end

local function word_matches(aux_table, word, target)
    if not target or #target == 0 then return true end
    local n = utf8.len(word) or 0
    if n == 0 then return false end
    if n == 1 then
        return char_matches(aux_table, word, target)
    end
    local chars = {}
    for _, cp in utf8.codes(word) do
        chars[#chars + 1] = utf8.char(cp)
    end
    if #target == 1 then
        return char_matches(aux_table, chars[1], target) or char_matches(aux_table, chars[#chars], target)
    end
    local c1, c2 = target:sub(1, 1), target:sub(2, 2)
    return (char_matches(aux_table, chars[1], c1) and char_matches(aux_table, chars[#chars], c2))
        or char_matches(aux_table, chars[1], target)
        or char_matches(aux_table, chars[#chars], target)
end

local function format_word_aux(aux_table, word)
    local n = utf8.len(word) or 0
    if n == 1 then
        local ac = aux_table[word]
        if ac and #ac > 0 then
            return "[" .. ac:gsub(" ", ",") .. "]"
        end
        return ""
    elseif n >= 2 then
        local chars = {}
        for _, cp in utf8.codes(word) do
            chars[#chars + 1] = utf8.char(cp)
        end
        local a1 = aux_table[chars[1]]
        local a2 = aux_table[chars[#chars]]
        if a1 and a2 then
            local c1 = a1:match("%S+") or ""
            local c2 = a2:match("%S+") or ""
            return "[" .. c1 .. "·" .. c2 .. "]"
        elseif a1 then
            return "[" .. (a1:match("%S+") or "") .. "]"
        end
    end
    return ""
end

local translator = {}

function translator.init(env)
    env.aux_table = load_aux_table()
    env.mem = nil
    pcall(function()
        -- 必须复用当前方案 double_pinyin_flypy（其 prism.bin 始终存在且直接按小鹤双拼索引 rime_ice.table.bin）
        env.mem = Memory(env.engine, env.engine.schema)
    end)
    env.radical_mem = nil
    pcall(function()
        env.radical_mem = Memory(env.engine, Schema("radical_pinyin"))
    end)
end

function translator.fini(env)
    if env.mem and env.mem.disconnect then pcall(function() env.mem:disconnect() end) end
    if env.radical_mem and env.radical_mem.disconnect then pcall(function() env.radical_mem:disconnect() end) end
    env.mem = nil
    env.radical_mem = nil
end

function translator.func(input, seg, env)
    local py_code, fuma = input:match("^([a-z']+)`([a-z]*)$")
    if not py_code or not env.mem then return end
    local clean = py_code:gsub("'", "")
    if #clean < 1 or #clean > 16 then return end

    local seen = {}
    local hits = {}
    local all_entries = {}

    local function collect(text, weight)
        if not text or #text == 0 then return end
        local prev = seen[text]
        if prev then
            if weight > prev.weight then prev.weight = weight end
            return
        end
        local item = { text = text, weight = weight or 0 }
        seen[text] = item
        all_entries[#all_entries + 1] = item
        if word_matches(env.aux_table, text, fuma) then
            hits[#hits + 1] = item
        end
    end

    -- 1. 用户词典高优命中（个人常用词排前）
    pcall(function()
        if env.mem:user_lookup(clean, false) then
            for entry in env.mem:iter_user() do
                collect(entry.text, (entry.weight or 0) + 1000000)
            end
        end
    end)

    -- 2. 主词典 rime_ice.table.bin 通过 double_pinyin_flypy.prism.bin 直接反查小鹤编码
    pcall(function()
        if env.mem:dict_lookup(clean, false, 600) then
            for entry in env.mem:iter_dict() do
                collect(entry.text, entry.weight or 0)
            end
        end
    end)

    -- 3. 若整词无直出（例如打了单个声母或截断），放宽预测查询
    if #all_entries == 0 then
        pcall(function()
            if env.mem:dict_lookup(clean, true, 300) then
                for entry in env.mem:iter_dict() do
                    collect(entry.text, entry.weight or 0)
                end
            end
        end)
    end

    if #all_entries == 0 then return end

    -- 4. 无小鹤形码命中时，回退 radical_pinyin 部件拆字（例如输入偏旁全拼）
    if #hits == 0 and #fuma > 0 and env.radical_mem then
        local rad_set = {}
        pcall(function()
            if env.radical_mem:dict_lookup(fuma, true, 300) then
                for entry in env.radical_mem:iter_dict() do
                    rad_set[entry.text] = true
                end
            end
        end)
        for _, item in ipairs(all_entries) do
            local off2 = utf8.offset(item.text, 2)
            local first_ch = off2 and item.text:sub(1, off2 - 1) or item.text
            if rad_set[item.text] or rad_set[first_ch] then
                hits[#hits + 1] = item
            end
        end
    end

    local source = (#hits > 0) and hits or all_entries
    local target_len = math.max(1, math.floor(#clean / 2))
    table.sort(source, function(a, b)
        local la, lb = utf8.len(a.text) or 99, utf8.len(b.text) or 99
        local da, db = math.abs(la - target_len), math.abs(lb - target_len)
        if da ~= db then return da < db end
        if la ~= lb then return la < lb end
        return a.weight > b.weight
    end)

    for i, item in ipairs(source) do
        if i > 60 then break end
        local comment = format_word_aux(env.aux_table, item.text)
        if #comment == 0 and #fuma == 0 then
            comment = "〔形码〕"
        end
        local cand = Candidate("flypy_aux", seg.start, seg._end, item.text, comment)
        cand.quality = 200000 - i
        yield(cand)
    end
end

return translator
