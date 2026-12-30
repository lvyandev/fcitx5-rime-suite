-- 智能下一词联想自学习翻译器：把你的个人高频续写词排在静态 predict.db 之前
local store = require("smart_predict.store")

local translator = {}

function translator.init(env)
    store.load()
end

function translator.func(input, seg, env)
    if not seg:has_tag("prediction") then return end
    local prev = store.last_commit
    if not prev or #prev == 0 then return end
    local list = store.lookup(prev)
    if not list then return end
    for i, item in ipairs(list) do
        -- Only promote genuinely repeated habits (count >= 2) above curated predict.db
        if (item.count or 1) >= 2 then
            local c = Candidate("prediction", seg.start, seg._end, item.word, "")
            c.quality = 2000 - i
            yield(c)
        end
    end
end

return translator
