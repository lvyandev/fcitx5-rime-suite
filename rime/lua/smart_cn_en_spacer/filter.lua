-- 智能中英/中数混输自动空格滤镜（覆盖候选词内部、跨次上屏与单次组词分段混输）
local shared = require("smart_cn_en_spacer.shared")

local SKIP_TYPES = {
    ["prediction"] = true,
    ["cmd_palette"] = true,
    ["emoji_search"] = true,
    ["super_symbols"] = true,
    ["calc"] = true,
    ["random_tools"] = true,
    ["dev_helper"] = true,
    ["snippet"] = true,
}

local function filter(input, env)
    local ctx = env.engine.context
    local prev_cache = {}

    for cand in input:iter() do
        local text = cand.text
        local ctype = cand.type or ""
        if text and #text > 0 and not SKIP_TYPES[ctype] then
            local out = text
            if shared.has_cn(out) and out:find("[A-Za-z0-9]") then
                out = shared.add_intra_spaces(out)
            end
            local start_pos = cand._start or 0
            local prev = prev_cache[start_pos]
            if prev == nil then
                prev = shared.get_prev_for_pos(ctx, start_pos)
                prev_cache[start_pos] = prev
            end
            if shared.need_space(prev, out) then
                out = " " .. out
            end
            if out ~= text then
                cand = cand:to_shadow_candidate(cand.type, out, cand.comment)
            end
        end
        yield(cand)
    end
end

return filter
