-- 自造词打标开关滤镜（默认关闭，按 Ctrl+Shift+T 开启后给 user_phrase/user_table 标 ✦ 方便识别并用 Ctrl+D 清理脏词）
local M = {}

local IS_USER = {
    user_phrase = true,
    user_table = true,
}

function M.func(input, env)
    local ctx = env.engine.context
    if not ctx:get_option("user_dict_tag") then
        for cand in input:iter() do
            yield(cand)
        end
        return
    end

    for cand in input:iter() do
        if IS_USER[cand.type] then
            local cur = cand.comment or ""
            local next_c = (#cur > 0) and (cur .. " ✦") or "✦"
            if cand:get_dynamic_type() == "Shadow" then
                local orig = cand:get_genuine()
                if orig then
                    cand = ShadowCandidate(orig, orig.type, cand.text, next_c)
                else
                    cand.comment = next_c
                end
            else
                cand.comment = next_c
            end
        end
        yield(cand)
    end
end

return M
