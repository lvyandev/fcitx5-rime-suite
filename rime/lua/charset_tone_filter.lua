-- 8105 通用规范汉字降噪过滤 + 按需带调拼音注释（支持一键开关，反查/辅码模式自动豁免）
local M = {}

local STD_8105 = nil
local TONE_MAP = nil

local function load_8105()
    if STD_8105 then return STD_8105 end
    local set = {}
    local path = rime_api.get_user_data_dir() .. "/cn_dicts/8105.dict.yaml"
    local f = io.open(path, "r")
    if f then
        local in_body = false
        for line in f:lines() do
            local s = line:match("^%s*(.-)%s*$")
            if s == "..." then
                in_body = true
            elseif in_body and s ~= "" and s:sub(1, 1) ~= "#" then
                local ch = s:match("^([^\t]+)")
                if ch and utf8.len(ch) == 1 then
                    set[ch] = true
                end
            end
        end
        f:close()
    end
    STD_8105 = set
    return set
end

local function load_tones()
    if TONE_MAP then return TONE_MAP end
    local tbl = {}
    local path = rime_api.get_user_data_dir() .. "/lua/data/tone_pinyin.txt"
    local f = io.open(path, "r")
    if f then
        for line in f:lines() do
            local ch, py = line:match("^([^\t]+)\t([^\r\n]+)")
            if ch and py then
                tbl[ch] = py
            end
        end
        f:close()
    end
    TONE_MAP = tbl
    return tbl
end

local function is_cjk_ideograph(cp)
    return (cp >= 0x3400 and cp <= 0x9FFF)
        or (cp >= 0xF900 and cp <= 0xFAFF)
        or (cp >= 0x20000 and cp <= 0x323AF)
end

local function is_exempt_type(t)
    return t == "user_phrase" or t == "user_table" or t == "table"
        or t == "predict" or t == "dev_helper" or t == "smart_ascii"
end

function M.init(env)
    env.std8105 = load_8105()
end

function M.func(input, env)
    local ctx = env.engine.context
    local code = ctx.input or ""
    local do_charset = ctx:get_option("charset_filter")
    local do_tone = ctx:get_option("tone_hint")

    -- 部件反查、Unicode 反查、辅码查字时自动关闭字集裁剪，保证生僻字查得到
    if do_charset and (code:find("`", 1, true) or code:sub(1, 2) == "uU" or code:sub(1, 1) == "U") then
        do_charset = false
    end

    if not do_charset and not do_tone then
        for cand in input:iter() do
            yield(cand)
        end
        return
    end

    local tone_tbl = do_tone and load_tones() or nil
    local std = env.std8105
    local bmp_tail = {}
    local yielded_count = 0

    local function maybe_annotate(cand)
        if not tone_tbl then return cand end
        if cand.comment and #cand.comment > 0 then return cand end
        if (utf8.len(cand.text) or 0) == 1 then
            local py = tone_tbl[cand.text]
            if py then
                if cand:get_dynamic_type() == "Shadow" then
                    local orig = cand:get_genuine()
                    if orig then
                        return ShadowCandidate(orig, orig.type, cand.text, py)
                    end
                end
                cand.comment = py
            end
        end
        return cand
    end

    for cand in input:iter() do
        if do_charset and not is_exempt_type(cand.type) and (utf8.len(cand.text) or 0) == 1 then
            local cp = utf8.codepoint(cand.text)
            if cp and is_cjk_ideograph(cp) and not std[cand.text] then
                if cp >= 0x20000 then
                    -- 丢弃 CJK Ext-B+ 极生僻扩展字，杜绝豆腐块与单字翻页噪音
                elseif #bmp_tail < 12 then
                    bmp_tail[#bmp_tail + 1] = maybe_annotate(cand)
                end
            else
                yield(maybe_annotate(cand))
                yielded_count = yielded_count + 1
            end
        else
            yield(maybe_annotate(cand))
            yielded_count = yielded_count + 1
        end
    end

    -- 8105 常用单字全部出完后，把少量 BMP 非常用单字沉底兜底（姓名/生僻字仍可翻到）
    for _, cand in ipairs(bmp_tail) do
        yield(cand)
    end
end

return M
