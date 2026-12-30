-- 双拼「音节级光标跳转」（#1：编码态按 Tab / Shift+Tab 按完整音节跳跃，快速改长句错字）
-- 放在 super_tips 之后：若有活跃 💡 提示则先由 super_tips 消费 Tab 上屏；否则按音节跳跃光标
local M = {}

local function collect_stops(ctx)
    local input = ctx.input or ""
    local len = #input
    if len < 2 then return nil end

    -- 小鹤双拼严格 2 码 1 音节：直接遍历整串 input，避免 caret_pos 移到中间后 spans() 丢失后半段切分点
    local stops = { 0 }
    local pos = 0
    while pos < len do
        local ch = input:sub(pos + 1, pos + 1)
        if ch == "'" then
            pos = pos + 1
            if stops[#stops] ~= pos then
                stops[#stops + 1] = pos
            end
        else
            pos = math.min(pos + 2, len)
            if stops[#stops] ~= pos then
                stops[#stops + 1] = pos
            end
        end
    end
    return stops
end

function M.func(key, env)
    if key:release() or key:ctrl() or key:alt() or key:super() then
        return 2
    end

    local repr = key:repr()
    local is_forward = (repr == "Tab" and not key:shift())
    local is_backward = (repr == "Shift+Tab" or repr == "ISO_Left_Tab" or repr == "Shift+ISO_Left_Tab")
    if not is_forward and not is_backward then
        return 2
    end

    local ctx = env.engine.context
    if not ctx:is_composing() or not ctx.input or #ctx.input < 2 then
        return 2
    end

    -- 跳过 /sym、/mima、dT、ofy、oai 等工具前缀
    local head3 = ctx.input:sub(1, 3)
    local head1 = ctx.input:sub(1, 1)
    if head1 == "/" or head3 == "ofy" or head3 == "oai" or head3 == "odt" or ctx.input:sub(1, 2) == "dT" then
        return 2
    end

    local stops = collect_stops(ctx)
    if not stops or #stops < 3 then
        return 2
    end

    local cur = ctx.caret_pos or #ctx.input
    local target = nil

    if is_forward then
        -- 从末尾按 Tab：跳到第 1 个音节起点（0）或第 2 个音节（2），方便从头逐字校对
        for i = 1, #stops do
            if stops[i] > cur then
                target = stops[i]
                break
            end
        end
        if not target then
            target = stops[1]
        end
    else
        for i = #stops, 1, -1 do
            if stops[i] < cur then
                target = stops[i]
                break
            end
        end
        if not target then
            target = stops[#stops]
        end
    end

    if target ~= nil and target ~= cur then
        ctx.caret_pos = target
        return 1
    end
    return 2
end

return M
