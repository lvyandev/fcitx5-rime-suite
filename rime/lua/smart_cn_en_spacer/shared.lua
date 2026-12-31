-- 智能中英/中数混输空格共享逻辑（filter + processor 共用）
-- 覆盖全部真实混输场景：
-- 1) 候选词内部：汉字 ⇄ ASCII 英文/数字自动补空格（用Docker -> 用 Docker、5G网络 -> 5G 网络、第1名 -> 第 1 名；保护中文日期 2026年12月31日）
-- 2) 跨次上屏 中文 -> 英文/数字：含选词上屏、Enter 原始英文、无候选 Space/标点、空闲态数字 0-9（测试 123 测试 / 测试 3.14 测试 / 测试 v19 版本）
-- 3) 跨次上屏 英文/数字 -> 中文：自动补前导空格
-- 4) 跨次上屏 英文 -> 英文：连续英文词自动补空格（严格区分字母与数字结尾，绝不拆断 3D / 5G / 2FA / 100ms）
-- 5) 同一次组词内分段混输（如 woysdocker 先选「我用」再选 Docker）：读取 ctx.composition 已确认段作为前文
-- 6) 文首防误加空格：支持 8 秒超时衰减 + Mac 切 App/切输入法重置标记 spacer_reset.ts + 空闲态回车/Shift+Enter/Esc/退格/方向键自动失效
local M = {}

local PROP_DIRTY = "smart_spacer_dirty"
local PROP_TS = "smart_spacer_ts"
local PROP_LAST = "smart_spacer_last"
local PROP_SEEN_RESET = "smart_spacer_seen_reset"
local HISTORY_MAX_AGE_SEC = 6

local function get_user_dir()
    if rime_api and rime_api.get_user_data_dir then
        return rime_api.get_user_data_dir() or ""
    end
    return ""
end

local function read_reset_token()
    local udir = get_user_dir()
    if #udir == 0 then return "" end
    local f = io.open(udir .. "/spacer_reset.ts", "r")
    if not f then return "" end
    local raw = f:read("*a") or ""
    f:close()
    return (raw:gsub("%s+", ""))
end

function M.set_dirty(ctx)
    if not ctx then return end
    pcall(function()
        ctx:set_property(PROP_DIRTY, "1")
        ctx:set_property(PROP_TS, "0")
        ctx:set_property(PROP_LAST, "")
    end)
end

function M.record_commit(ctx, text)
    if not ctx then return end
    pcall(function()
        local s = text or ""
        if #s == 0 then
            local ok, lt = pcall(function() return ctx.commit_history:latest_text() end)
            if ok and lt then s = lt end
        end
        ctx:set_property(PROP_DIRTY, "")
        ctx:set_property(PROP_TS, tostring(os.time()))
        ctx:set_property(PROP_LAST, s)
        ctx:set_property(PROP_SEEN_RESET, read_reset_token())
    end)
end

function M.clear_dirty(ctx)
    M.record_commit(ctx, "")
end

function M.is_dirty(ctx)
    if not ctx then return false end
    local ok, val = pcall(function() return ctx:get_property(PROP_DIRTY) end)
    return ok and val == "1"
end

function M.get_commit_ts(ctx)
    if not ctx then return 0 end
    local ok, val = pcall(function() return ctx:get_property(PROP_TS) end)
    if ok and val then
        return tonumber(val) or 0
    end
    return 0
end

function M.get_seen_reset(ctx)
    if not ctx then return "" end
    local ok, val = pcall(function() return ctx:get_property(PROP_SEEN_RESET) end)
    return (ok and val) or ""
end

function M.get_last_text(ctx)
    if not ctx then return "" end
    local ok, val = pcall(function() return ctx:get_property(PROP_LAST) end)
    return (ok and val) or ""
end

function M.is_cn_date_phrase(s)
    if not s or #s == 0 then return false end
    -- 保护标准中文日期/时刻写法不被拆散（如 2026年12月31日 / 12月31日 / 2026年）
    if s:match("^%d+年$") or s:match("^%d+年%d+月$") or s:match("^%d+年%d+月%d+[日号]$") or s:match("^%d+月%d+[日号]$") then
        return true
    end
    return false
end

function M.add_intra_spaces(s)
    if M.is_cn_date_phrase(s) then
        return s
    end
    s = s:gsub("([\228-\233][\128-\191][\128-\191])([A-Za-z0-9])", "%1 %2")
    s = s:gsub("([A-Za-z0-9])([\228-\233][\128-\191][\128-\191])", "%1 %2")
    return s
end

function M.has_cn(s)
    return s ~= nil and s:find("[\228-\233][\128-\191][\128-\191]") ~= nil
end

function M.starts_with_cn(s)
    return s ~= nil and s:find("^[\228-\233][\128-\191][\128-\191]") ~= nil
end

function M.ends_with_cn(s)
    return s ~= nil and s:find("[\228-\233][\128-\191][\128-\191]$") ~= nil
end

function M.ends_with_ascii_alnum(s)
    if not s or #s == 0 then return false end
    if s:find("[/:@._%-~%s%(%[%{<\"'`]$") then return false end
    return s:find("[A-Za-z0-9]$") ~= nil
end

function M.ends_with_en_letter(s)
    if not s or #s == 0 then return false end
    if s:find("[/:@._%-~%s%(%[%{<\"'`]$") then return false end
    return s:find("[A-Za-z]$") ~= nil
end

function M.starts_with_ascii_word(s)
    if not s or #s == 0 then return false end
    local c1 = s:sub(1, 1)
    -- 任意英文字母开头（含单字母 B/C/A 与 https://、foo@bar.com 等）
    if c1:find("[A-Za-z]") ~= nil then
        return true
    end
    -- 任意数字开头（如 123 / 2026-12-30 / 12:30 / 3D / 5G / 2FA / 5G 网络 / 第 1 名）
    if c1:find("[0-9]") ~= nil then
        return true
    end
    return false
end

function M.is_pure_english_word(s)
    if not s or #s == 0 then return false end
    if s:sub(1, 1):find("[A-Za-z]") == nil then return false end
    if s:find("[\128-\255]") then return false end
    if s:find("://") or s:find("@") or s:find("/") then return false end
    return true
end

function M.need_space(prev, out)
    if not prev or #prev == 0 or not out or #out == 0 then
        return false
    end
    if out:sub(1, 1) == " " then
        return false
    end
    if M.ends_with_ascii_alnum(prev) and M.starts_with_cn(out) then
        return true
    end
    if M.ends_with_cn(prev) and M.starts_with_ascii_word(out) then
        return true
    end
    if M.ends_with_en_letter(prev) and M.is_pure_english_word(out) then
        return true
    end
    return false
end

function M.get_history_prev(ctx)
    if not ctx or M.is_dirty(ctx) then
        return ""
    end
    local ts = M.get_commit_ts(ctx)
    -- 未记录过有效上屏时间戳时绝不回读旧历史，杜绝首次输入/部署后文首误加空格
    if ts <= 0 then
        return ""
    end
    local now = os.time()
    -- 超时衰减：超过 6 秒未连续输入（如切换聊天/发送后开始新句），视为文首不补前导空格
    if (now - ts) > HISTORY_MAX_AGE_SEC then
        return ""
    end
    -- 跨应用 / 切换输入法 / 鼠标点击 / ⌘ 快捷键一次性令牌比对（彻底消除同秒 rts>=ts 竞态）
    local cur_reset = read_reset_token()
    if #cur_reset > 0 and cur_reset ~= M.get_seen_reset(ctx) then
        return ""
    end
    local last = M.get_last_text(ctx)
    if #last > 0 then
        return last
    end
    local ok, latest = pcall(function()
        return ctx.commit_history:latest_text()
    end)
    if ok and latest then
        return latest
    end
    return ""
end

-- 提取当前 composition 中位于 byte_pos 之前的已确认段文本
function M.confirmed_prefix_before(ctx, byte_pos)
    if not ctx or not byte_pos or byte_pos <= 0 then
        return ""
    end
    local ok, text = pcall(function()
        local comp = ctx.composition
        if not comp or comp:empty() then return "" end
        local segs = comp:toSegmentation():get_segments()
        if not segs or #segs == 0 then return "" end
        local parts = {}
        local inp = ctx.input or ""
        for i = 1, #segs do
            local s = segs[i]
            if s._end <= byte_pos then
                local sc = s:get_selected_candidate()
                if sc and sc.text then
                    parts[#parts + 1] = sc.text
                elseif not s:has_tag("phony") then
                    parts[#parts + 1] = inp:sub(s._start + 1, s._end)
                end
            end
        end
        return table.concat(parts)
    end)
    return (ok and text) or ""
end

-- 提取当前 composition 最后一个未确认段之前的已确认前缀与起始字节位置
function M.confirmed_prefix_and_end(ctx)
    local ok, confirmed, tail_start = pcall(function()
        local comp = ctx.composition
        if not comp or comp:empty() then return "", 0 end
        local segs = comp:toSegmentation():get_segments()
        if not segs or #segs <= 1 then return "", 0 end
        local parts = {}
        local inp = ctx.input or ""
        local last_end = 0
        for i = 1, #segs - 1 do
            local s = segs[i]
            local sc = s:get_selected_candidate()
            if sc and sc.text then
                parts[#parts + 1] = sc.text
                last_end = s._end
            elseif not s:has_tag("phony") then
                parts[#parts + 1] = inp:sub(s._start + 1, s._end)
                last_end = s._end
            end
        end
        return table.concat(parts), last_end
    end)
    if ok then
        return confirmed or "", tail_start or 0
    end
    return "", 0
end

function M.get_prev_for_pos(ctx, start_pos)
    if start_pos and start_pos > 0 then
        local confirmed = M.confirmed_prefix_before(ctx, start_pos)
        if #confirmed > 0 then
            return confirmed
        end
    end
    return M.get_history_prev(ctx)
end

return M
