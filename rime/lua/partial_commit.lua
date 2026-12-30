-- 长句按需截断上屏（借鉴万象拼音 partial_commit.lua）
-- 候选展开时按 Ctrl+1 ~ Ctrl+9：只上屏前 N 个汉字，剩余未选拼音原地保留继续选词
local M = {}

local DIGIT = {
    [0x31] = 1, [0x32] = 2, [0x33] = 3, [0x34] = 4, [0x35] = 5,
    [0x36] = 6, [0x37] = 7, [0x38] = 8, [0x39] = 9,
}
local KP = {
    [0xFFB1] = 1, [0xFFB2] = 2, [0xFFB3] = 3, [0xFFB4] = 4, [0xFFB5] = 5,
    [0xFFB6] = 6, [0xFFB7] = 7, [0xFFB8] = 8, [0xFFB9] = 9,
}

local function utf8_head(s, n)
    if not s or s == "" or n <= 0 then return "" end
    local offset = utf8.offset(s, n + 1)
    return offset and s:sub(1, offset - 1) or s
end

local function confirmed_prefix(ctx)
    local segs = ctx.composition:toSegmentation():get_segments()
    if not segs or #segs == 0 then return "", 0 end
    local parts = {}
    for i = 1, #segs - 1 do
        local seg = segs[i]
        local cand = seg:get_selected_candidate()
        if cand then
            parts[#parts + 1] = cand.text
        elseif not seg:has_tag("phony") then
            parts[#parts + 1] = ctx.input:sub(seg._start + 1, seg._end)
        end
    end
    return table.concat(parts), segs[#segs]._start
end

function M.init(env)
    local ctx = env.engine.context
    env._pending_rest = nil
    env._update_conn = ctx.update_notifier:connect(function(c)
        local rest = env._pending_rest
        if rest == nil then return end
        env._pending_rest = nil
        c.input = rest
        if c.clear_non_confirmed_composition then
            c:clear_non_confirmed_composition()
        end
        if c.caret_pos ~= nil then
            c.caret_pos = #rest
        end
    end)
end

function M.fini(env)
    if env._update_conn then
        env._update_conn:disconnect()
        env._update_conn = nil
    end
    env._pending_rest = nil
end

function M.func(key, env)
    if key:release() or not key:ctrl() or key:alt() or key:super() then
        return 2
    end
    local n = DIGIT[key.keycode] or KP[key.keycode]
    if not n then return 2 end

    local ctx = env.engine.context
    if not ctx:is_composing() or not ctx:has_menu() or #ctx.input == 0 then
        return 2
    end

    local cand = ctx:get_selected_candidate() or ctx:get_candidate(0)
    if not cand or not cand.text or #cand.text == 0 then
        return 2
    end

    local lead, body = cand.text:match("^(%s*)(.*)$")
    local cand_len = utf8.len(body or "") or 0
    if cand_len <= 1 then return 2 end

    local prefix, base = confirmed_prefix(ctx)
    local cut_byte = nil

    local ok, spans = pcall(function() return ctx.composition:spans() end)
    if ok and spans then
        local vertices = type(spans.vertices) == "function" and spans:vertices() or spans.vertices
        if vertices and #vertices >= 2 then
            local stops = {}
            for _, v in ipairs(vertices) do
                if v >= base then stops[#stops + 1] = v end
            end
            local avail = #stops - 1
            if avail >= 1 then
                local use_n = math.min(n, avail, cand_len)
                if use_n >= 1 and use_n < cand_len then
                    n = use_n
                    cut_byte = stops[n + 1]
                elseif use_n >= cand_len then
                    n = cand_len
                    cut_byte = stops[cand_len + 1] or #ctx.input
                end
            end
        end
    end

    -- 双拼兜底切分（每字 2 码，跳过手动分隔符 '）
    if not cut_byte then
        if n >= cand_len then return 2 end
        local pos = base
        local syl = 0
        while pos < #ctx.input and syl < n do
            if ctx.input:sub(pos + 1, pos + 1) == "'" then
                pos = pos + 1
            else
                pos = pos + 2
                syl = syl + 1
            end
        end
        cut_byte = math.min(pos, #ctx.input)
    end

    local head = (lead or "") .. utf8_head(body, n)
    local rest = ctx.input:sub(cut_byte + 1)
    if rest:sub(1, 1) == "'" or rest:sub(1, 1) == " " then
        rest = rest:sub(2)
    end

    env.engine:commit_text(prefix .. head)
    if #rest == 0 then
        ctx:clear()
    else
        env._pending_rest = rest
        ctx:refresh_non_confirmed_composition()
    end
    return 1
end

return M
