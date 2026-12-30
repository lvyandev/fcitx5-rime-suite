-- 手动一键置顶候选词滤镜（将 Ctrl+P 置顶的词条提至第 1 候选）
local store = require("super_pin.store")

local filter = {}

function filter.init(env)
    store.load()
end

function filter.func(input, env)
    local ok, code = pcall(function()
        return (env.engine.context.input or ""):gsub("%s+", "")
    end)
    local target = (ok and code and #code > 0) and store.get(code) or nil
    if not target then
        for cand in input:iter() do
            yield(cand)
        end
        return
    end

    local rest = {}
    local found = false
    for cand in input:iter() do
        if not found and cand.text == target then
            yield(cand)
            found = true
        else
            table.insert(rest, cand)
            if #rest >= 80 then break end
        end
    end
    for _, c in ipairs(rest) do
        yield(c)
    end
    for cand in input:iter() do
        yield(cand)
    end
end

return filter
