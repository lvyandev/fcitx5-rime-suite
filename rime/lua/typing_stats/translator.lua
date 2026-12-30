-- 趣味打字战报翻译器（输入 dTstat 或 dTtj 查看今日/本月/历史统计）
local store = require("typing_stats.store")

local translator = {}

function translator.init(env)
    store.load()
end

function translator.func(input, seg, env)
    if input ~= "dTstat" and input ~= "dTtj" and input ~= "odts" and input ~= "odtstat" then return end
    store.rollover(os.time())
    if store.state.dirty > 0 then
        store.save()
    end
    local st = store.state
    local speed = st.last_cpm > 0 and string.format("，近期均速 %d 字/分", st.last_cpm) or ""
    local c1 = Candidate("typing_stats", seg.start, seg._end,
        string.format("今日已输入 %d 字（%d 次%s）", st.day_chars, st.day_commits, speed),
        "今日战报")
    c1.quality = 99999
    yield(c1)

    local c2 = Candidate("typing_stats", seg.start, seg._end,
        string.format("本月累计 %d 字 | 历史总计 %d 字（%d 次）", st.month_chars, st.total_chars, st.total_commits),
        "累计统计")
    c2.quality = 99998
    yield(c2)
end

return translator
