-- 三端统一 💡 交互式快捷命令面板翻译器 + 无冲突即时计算器 (/=)（紧凑版）
local shared = require("cmd_palette.shared")

local translator = {}

function translator.func(input, seg, env)
    -- 1. / 或 /? 或 /h：💡 紧凑快捷命令面板
    if input == "/" or input == "/?" or input == "/h" or input == "/help" then
        local base_q = 200000
        if input == "/" then
            local slash = Candidate("punct", seg.start, seg._end, "/", "💡命令")
            slash.quality = base_q + 50
            yield(slash)
        end
        for i, it in ipairs(shared.PALETTE_ITEMS) do
            local c = Candidate("cmd_palette", seg.start, seg._end, it.text, it.comment)
            c.quality = base_q - i
            yield(c)
        end
        return
    end

    -- 2. dT 刚输完前缀：紧凑开发者子命令
    if input == "dT" then
        for i, it in ipairs(shared.DT_GUIDE) do
            local c = Candidate("cmd_palette", seg.start, seg._end, it.text, it.comment)
            c.quality = 200000 - i
            yield(c)
        end
        return
    end

    -- 3. oai / ofy 刚输完前缀：简短提示
    if input == "oai" then
        local c1 = Candidate("cmd_palette", seg.start, seg._end, "🤖打双拼描述需求", "⌃⌥C上屏")
        c1.quality = 200000
        yield(c1)
        return
    end

    if input == "ofy" then
        local c1 = Candidate("cmd_palette", seg.start, seg._end, "🌐打双拼写中文", "⌃⌥C上屏")
        c1.quality = 200000
        yield(c1)
        return
    end

    -- 4. /= 无冲突即时计算器
    if input:sub(1, 2) == "/=" then
        local expr = input:sub(3)
        if #expr == 0 then
            local tip = Candidate("calc", seg.start, seg._end, "", "🧮输算式如128*3")
            tip.quality = 200000
            yield(tip)
            return
        end
        local res = shared.safe_eval_calc(expr)
        if res then
            local c1 = Candidate("calc", seg.start, seg._end, res, "回车上屏")
            c1.quality = 200000
            yield(c1)
            local c2 = Candidate("calc", seg.start, seg._end, expr .. "=" .. res, "含算式")
            c2.quality = 199999
            yield(c2)
        else
            local c = Candidate("calc", seg.start, seg._end, expr, "算式中…")
            c.quality = 199990
            yield(c)
        end
        return
    end
end

return translator
