-- 上屏历史回溯翻译器（输入 dTh 或 dThis 调出最近 5 条上屏文字）
local store = require("commit_history.store")

local translator = {}

function translator.init(env)
    store.load()
end

function translator.func(input, seg, env)
    if input ~= "dTh" and input ~= "dThis" and input ~= "odth" and input ~= "odthis" then return end
    if #store.items == 0 then
        local c = Candidate("commit_history", seg.start, seg._end, "", "暂无最近上屏记录")
        c.quality = 99999
        yield(c)
        return
    end
    for i, text in ipairs(store.items) do
        local c = Candidate("commit_history", seg.start, seg._end, text, string.format("最近 #%d", i))
        c.quality = 99999 - i
        yield(c)
    end
end

return translator
