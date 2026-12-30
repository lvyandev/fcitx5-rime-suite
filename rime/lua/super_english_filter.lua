-- 中英混输增强滤镜（#4，借鉴万象 super_english.lua）：
-- 1) 配合 Ctrl+Shift+A（en_case_upper 开关）：开启时纯英文候选默认以 Title/UPPER 优先展示
-- 2) 常规模式下，当输入为纯 ASCII 字母 (>=2) 且存在精确匹配的英文候选时，在尾部轻派生 Title / UPPER 变体（零侵占中文首屏）
local function is_pure_ascii_word(s)
    return s and #s >= 2 and s:match("^[A-Za-z][A-Za-z0-9_%-]*$") ~= nil
end

local function to_title(s)
    return s:sub(1, 1):upper() .. s:sub(2):lower()
end

local function filter(input, env)
    local ctx = env.engine.context
    local raw = ctx.input or ""
    local upper_mode = ctx:get_option("en_case_upper")
    local raw_is_ascii = raw:match("^[A-Za-z][A-Za-z0-9_%-]*$") ~= nil and #raw >= 2

    local seen = {}
    local exact_en = nil
    local count = 0

    for cand in input:iter() do
        count = count + 1
        local text = cand.text or ""
        local out_cand = cand

        if upper_mode and is_pure_ascii_word(text) and cand.type ~= "prediction" then
            local up = text:upper()
            if up ~= text and not seen[up] then
                out_cand = cand:to_shadow_candidate(cand.type, up, (cand.comment or "") ~= "" and cand.comment or "UPPER")
                text = up
            end
        end

        seen[text] = true
        if raw_is_ascii and not exact_en and is_pure_ascii_word(text) and text:lower() == raw:lower() then
            exact_en = { cand = cand, text = text }
        end

        yield(out_cand)

        -- 在前 5 个候选后附带精确匹配的英文大小写变体，不打扰中文首屏排序
        if exact_en and count == 5 then
            local base = exact_en.text
            local variants = {
                { to_title(base), "Title" },
                { base:upper(), "UPPER" },
                { base:lower(), "lower" },
            }
            for _, v in ipairs(variants) do
                if not seen[v[1]] then
                    seen[v[1]] = true
                    yield(exact_en.cand:to_shadow_candidate("en_case", v[1], v[2]))
                end
            end
            exact_en = nil
        end
    end

    if exact_en then
        local base = exact_en.text
        local variants = {
            { to_title(base), "Title" },
            { base:upper(), "UPPER" },
            { base:lower(), "lower" },
        }
        for _, v in ipairs(variants) do
            if not seen[v[1]] then
                seen[v[1]] = true
                yield(exact_en.cand:to_shadow_candidate("en_case", v[1], v[2]))
            end
        end
    end
end

return filter
