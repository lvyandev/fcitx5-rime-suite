-- 三端统一 💡 交互式快捷命令面板翻译器 + 无冲突即时计算器 (/=)（紧凑版）
local shared = require("cmd_palette.shared")

local translator = {}

local function is_android_env()
    local udir = (rime_api and rime_api.get_user_data_dir and rime_api.get_user_data_dir()) or ""
    local dist = (rime_api and rime_api.get_distribution_code_name and rime_api.get_distribution_code_name()) or ""
    return udir:find("/Android/data/", 1, true) ~= nil
        or udir:find("/data/user/", 1, true) ~= nil
        or udir:find("/sdcard/", 1, true) ~= nil
        or udir:find("/storage/", 1, true) ~= nil
        or dist:lower():find("android", 1, true) ~= nil
end

function translator.init(env)
    env.is_android = is_android_env()
end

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

    -- 2. dT 刚输完前缀：前 5 位直接出真实日期/时间/时间戳（一键上屏），后面附可展开子工具
    if input == "dT" then
        local weekdays = { "星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六" }
        local sec = os.time()
        local dt = os.date("*t", sec)
        local wday = weekdays[dt.wday] or ""
        local direct = {
            { os.date("%Y-%m-%d", sec), "今日日期" },
            { os.date("%Y-%m-%d %H:%M:%S", sec), "当前时间" },
            { string.format("%04d年%02d月%02d日 %s", dt.year, dt.month, dt.day, wday), "中文日期" },
            { tostring(sec), "Unix秒" },
            { tostring(sec) .. "000", "Unix毫秒" },
        }
        for i, item in ipairs(direct) do
            local c = Candidate("dev_helper", seg.start, seg._end, item[1], item[2])
            c.quality = 200020 - i
            yield(c)
        end
        for i, it in ipairs(shared.DT_GUIDE) do
            local c = Candidate("cmd_palette", seg.start, seg._end, it.text, it.comment)
            c.quality = 200000 - i
            yield(c)
        end
        return
    end

    -- 3. oai / ofy 刚输完前缀：清晰示例提示（空文本防误点上屏占位字）
    if input == "oai" then
        local hint = env.is_android
            and "🤖建议下滑W键打开随手查生成命令"
            or "🤖接着打双拼如查8080端口 · ⌥Space→C上屏"
        local c1 = Candidate("cmd_palette", seg.start, seg._end, "", hint)
        c1.quality = 200000
        yield(c1)
        return
    end

    if input == "ofy" then
        local hint = env.is_android
            and "🌐建议下滑R键直接AI翻译"
            or "🌐接着打双拼写中文如明天开会 · ⌥Space→C上屏"
        local c1 = Candidate("cmd_palette", seg.start, seg._end, "", hint)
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
