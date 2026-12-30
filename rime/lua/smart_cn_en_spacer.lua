-- 全方向智能中英空格滤镜（覆盖全部 4 种真实边界，纯 ASCII + UTF-8 字节判断，免疫 macOS locale Bug）：
-- 1) 候选词内部：汉字 ⇄ ASCII 英文自动补空格（用Docker -> 用 Docker）
-- 2) 跨次上屏 中文 -> 英文：刚上屏汉字，再打英文词自动补前导空格（用 + Docker -> 用 Docker）
-- 3) 跨次上屏 英文 -> 中文：刚上屏英文词，再打汉字自动补前导空格（Docker + 很方便 -> Docker 很方便）
-- 4) 跨次上屏 英文 -> 英文：连续英文词自动补空格（Docker + Compose -> Docker Compose）
-- 严格豁免路径 (/a/b)、CLI 参数 (--flag)、网址/域名 (. / : @ - _)、标点与单字符符号，绝不乱加空格
local function add_intra_spaces(s)
    s = s:gsub("([\228-\233][\128-\191][\128-\191])([A-Za-z0-9])", "%1 %2")
    s = s:gsub("([A-Za-z0-9])([\228-\233][\128-\191][\128-\191])", "%1 %2")
    return s
end

local function has_cn(s)
    return s:find("[\228-\233][\128-\191][\128-\191]") ~= nil
end

local function starts_with_cn(s)
    return s:find("^[\228-\233][\128-\191][\128-\191]") ~= nil
end

local function ends_with_cn(s)
    return s:find("[\228-\233][\128-\191][\128-\191]$") ~= nil
end

local function ends_with_ascii_word(s)
    if not s or #s == 0 then return false end
    if s:find("[/:@._%-~%s%(%[%{<\"'`]$") then return false end
    return s:find("[A-Za-z0-9]$") ~= nil
end

local function is_pure_english_word(s)
    if not s or #s < 2 then return false end
    if s:sub(1, 1):find("[A-Za-z]") == nil then return false end
    if s:find("[\128-\255]") then return false end
    if s:find("://") or s:find("@") or s:find("/") then return false end
    return true
end

local function starts_with_english_word(s)
    if not s or #s < 2 then return false end
    if s:find("://") or s:find("@") then return false end
    return s:find("^[A-Za-z][A-Za-z0-9_%-]*") ~= nil
end

local function smart_cn_en_spacer(input, env)
    local prev = ""
    local ok, latest = pcall(function()
        return env.engine.context.commit_history:latest_text()
    end)
    if ok and latest then
        prev = latest
    end
    local prev_is_en = ends_with_ascii_word(prev)
    local prev_is_cn = ends_with_cn(prev)

    for cand in input:iter() do
        local text = cand.text
        local ctype = cand.type or ""
        -- 跳过特殊工具候选（符号/Emoji/命令引导/计算器/密码/历史）
        if text and #text > 0
            and ctype ~= "prediction"
            and ctype ~= "cmd_palette"
            and ctype ~= "emoji_search"
            and ctype ~= "super_symbols"
            and ctype ~= "calc"
            and ctype ~= "random_tools"
            and ctype ~= "dev_helper"
        then
            local out = text
            if has_cn(out) and out:find("[A-Za-z]") then
                out = add_intra_spaces(out)
            end
            if prev_is_en and starts_with_cn(out) then
                out = " " .. out
            elseif prev_is_cn and starts_with_english_word(out) then
                out = " " .. out
            elseif prev_is_en and is_pure_english_word(out) then
                out = " " .. out
            end
            if out ~= text then
                cand = cand:to_shadow_candidate(cand.type, out, cand.comment)
            end
        end
        yield(cand)
    end
end

return smart_cn_en_spacer
