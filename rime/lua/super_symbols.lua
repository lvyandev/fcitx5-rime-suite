-- 超级符号模糊搜索（#2，借鉴万象 super_symbols.lua）
-- 用法：
--   /sym            显示高频常用符号 + 分类引导
--   /sym/arrow      按分类或中英文拼音关键词过滤（支持 /sym.math、/sym?ok、/sym/jt、/sym/mac 等）
local CACHE = nil

local function load_symbols()
    if CACHE then return CACHE end
    local list = {}
    local path = rime_api.get_user_data_dir() .. "/lua/data/super_symbols.txt"
    local f = io.open(path, "r")
    if f then
        for line in f:lines() do
            local s = line:match("[^\r\n]+")
            if s and s:sub(1, 1) ~= "#" then
                local cat, kws, sym, label = s:match("^([^\t]+)\t([^\t]+)\t([^\t]+)\t(.+)$")
                if cat and kws and sym and label then
                    list[#list + 1] = {
                        cat = cat:lower(),
                        kws = "," .. kws:lower() .. ",",
                        sym = sym,
                        label = label,
                        search = (cat .. " " .. kws .. " " .. label):lower(),
                    }
                end
            end
        end
        f:close()
    end
    CACHE = list
    return list
end

local HOT_DEFAULTS = {
    { "→", "箭头 /sym/arrow" },
    { "✅", "状态 /sym/check" },
    { "⌘", "按键 /sym/mac" },
    { "≠", "数学 /sym/math" },
    { "①", "序号 /sym/num" },
    { "α", "希腊 /sym/greek" },
    { "℃", "单位 /sym/unit" },
    { "¥", "货币 /sym/money" },
    { "•", "制表 /sym/box" },
    { "「」", "标点 /sym/punct" },
    { "¯\\_(ツ)_/¯", "颜文字 /sym/kao" },
}

local function translator(input, seg, env)
    if not input or input:sub(1, 4) ~= "/sym" then
        return
    end
    local rest = input:sub(5)
    -- 允许 /sym、/sym/...、/sym....、/sym?...
    if rest == "" or rest == "/" or rest == "." or rest == "?" then
        for i, item in ipairs(HOT_DEFAULTS) do
            local c = Candidate("super_sym", seg.start, seg._end, item[1], item[2])
            c.quality = 10000 - i
            yield(c)
        end
        return
    end

    local sep = rest:sub(1, 1)
    if sep ~= "/" and sep ~= "." and sep ~= "?" then
        return
    end
    local q = rest:sub(2):lower()
    if q == "" then return end

    local syms = load_symbols()
    local exact_cat = {}
    local kw_hit = {}
    local fuzzy_hit = {}

    for _, item in ipairs(syms) do
        if item.cat == q or item.cat:sub(1, #q) == q then
            exact_cat[#exact_cat + 1] = item
        elseif item.kws:find("," .. q, 1, true) then
            kw_hit[#kw_hit + 1] = item
        elseif item.search:find(q, 1, true) then
            fuzzy_hit[#fuzzy_hit + 1] = item
        end
    end

    local emitted = 0
    local seen = {}
    local function emit_group(grp, base_q)
        for _, item in ipairs(grp) do
            if not seen[item.sym] then
                seen[item.sym] = true
                emitted = emitted + 1
                local c = Candidate("super_sym", seg.start, seg._end, item.sym, item.label)
                c.quality = base_q - emitted
                yield(c)
                if emitted >= 36 then return end
            end
        end
    end

    emit_group(exact_cat, 20000)
    if emitted < 36 then emit_group(kw_hit, 15000) end
    if emitted < 36 then emit_group(fuzzy_hit, 10000) end
end

return translator
