-- 开发者 & 趣味效率箱（前缀 dT，零双拼冲突）
-- 用法：
--   dTnow / dTts    当前时间戳（秒/毫秒）与 ISO 8601
--   dTdate / dTwk   今日中文日期星期 / 明天 / 昨天 / 下周一 / 周次季度
--   dTp / dTb       成对括号与引号（OPPO 端上屏后光标自动回中）
--   dTuuid / dTid   UUID v4（小写/大写）/ 21位 NanoID / 12位短 Hex ID
--   dT#2F6BFF       Hex 颜色转 RGB / HSL / Flutter Color(0xFF...)（Mac 候选栏带真彩色圆点）
--   dTh             最近 5 条上屏历史回溯（由 commit_history 模块提供）
--   dTstat          今日/本月/历史打字战报（由 typing_stats 模块提供）
--   dT1735358400    10位秒 / 13位毫秒时间戳转可读时间
--   dT255 / dT0xff / dTb101010  进制互转
--   dT2g / dT512m   存储单位换算（b/k/m/g/t）
--   dTpw            强随机密码 / Token 生成器
--   dTtz            世界时钟（上海/UTC/美西/美东/东京/伦敦）
--   dTk / dTs       精选颜文字 / 效率符号
--   dTdice / dTcoin / dTrand  掷骰子 / 抛硬币 / 随机数

local seed_counter = 0

local function reseed()
    seed_counter = seed_counter + 1
    local t = tostring({})
    local addr = tonumber(t:match("0x([0-9a-fA-F]+)"), 16) or 0
    math.randomseed(os.time() + math.floor(os.clock() * 1000000) + addr + seed_counter * 7919)
    math.random(); math.random()
end

local function rand_str(charset, len)
    local out = {}
    local n = #charset
    for i = 1, len do
        local idx = math.random(1, n)
        out[i] = charset:sub(idx, idx)
    end
    return table.concat(out)
end

local function gen_uuid4()
    local tmpl = "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx"
    return (tmpl:gsub("[xy]", function(c)
        local v = (c == "x") and math.random(0, 15) or math.random(8, 11)
        return string.format("%x", v)
    end))
end

local function rgb_to_hsl(r, g, b)
    r, g, b = r / 255, g / 255, b / 255
    local maxv = math.max(r, g, b)
    local minv = math.min(r, g, b)
    local h, s, l = 0, 0, (maxv + minv) / 2
    if maxv ~= minv then
        local d = maxv - minv
        s = l > 0.5 and (d / (2 - maxv - minv)) or (d / (maxv + minv))
        if maxv == r then
            h = (g - b) / d + (g < b and 6 or 0)
        elseif maxv == g then
            h = (b - r) / d + 2
        else
            h = (r - g) / d + 4
        end
        h = h / 6
    end
    return math.floor(h * 360 + 0.5), math.floor(s * 100 + 0.5), math.floor(l * 100 + 0.5)
end

local function to_bin(n)
    if n == 0 then return "0" end
    local bits = {}
    local v = n
    while v > 0 do
        table.insert(bits, 1, tostring(v % 2))
        v = v // 2
    end
    return table.concat(bits)
end

local function fmt_num(x)
    local s = string.format("%.4f", x)
    s = s:gsub("0+$", ""):gsub("%.$", "")
    return s
end

local function emit(seg, text, comment)
    local cand = Candidate("dev_helper", seg.start, seg._end, text, comment)
    cand.quality = 99999
    yield(cand)
end

local WEEKDAYS = { "星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六" }

local function translator(input, seg, env)
    local body = nil
    if input:sub(1, 2) == "dT" then
        body = input:sub(3)
    elseif input:sub(1, 3) == "odt" then
        body = input:sub(4)
    else
        return
    end

    if body == "" then
        if input == "dT" then
            -- dT 首页已由 cmd_palette.translator 提供 5 项直接日期/时间戳 + 可展开子工具
            return
        end
        local sec = os.time()
        emit(seg, os.date("%Y-%m-%d", sec), "今日日期")
        emit(seg, os.date("%Y-%m-%d %H:%M:%S", sec), "当前时间")
        emit(seg, tostring(sec), "Unix秒 · odtd日期 odth历史 odtuID odtp密码 odtz时区")
        return
    end

    local lower = body:lower()
    -- 全小写手机单手简写映射（免 Shift）
    local ALIAS = {
        n = "now",
        d = "date",
        u = "uuid",
        p = "pw",
        z = "tz",
        k = "k",
        b = "p",
    }
    if ALIAS[lower] then
        lower = ALIAS[lower]
    end

    -- 1. 当前时间/时间戳
    if lower == "now" or lower == "ts" then
        local sec = os.time()
        emit(seg, tostring(sec), "Unix 秒级时间戳")
        emit(seg, tostring(sec) .. "000", "Unix 毫秒级时间戳")
        emit(seg, os.date("%Y-%m-%d %H:%M:%S", sec), "本地时间")
        emit(seg, os.date("%Y-%m-%dT%H:%M:%S+08:00", sec), "ISO 8601")
        return
    end

    -- 1b. 智能日期 / 星期 / 明天 / 昨天 / 下周一 / 周次季度
    if lower == "date" or lower == "wk" then
        local now = os.time()
        local dt = os.date("*t", now)
        local wday = WEEKDAYS[dt.wday] or ""
        local q = math.floor((dt.month - 1) / 3) + 1
        local iso_w = os.date("%W", now)
        local days_to_next_mon = ((9 - dt.wday) % 7)
        if days_to_next_mon == 0 then days_to_next_mon = 7 end
        emit(seg, string.format("%04d年%02d月%02d日 %s", dt.year, dt.month, dt.day, wday), "今日日期")
        emit(seg, os.date("%Y-%m-%d", now + 86400), "明天")
        emit(seg, os.date("%Y-%m-%d", now - 86400), "昨天")
        emit(seg, os.date("%Y-%m-%d", now + days_to_next_mon * 86400), "下周一")
        emit(seg, string.format("%04d年第%d周 · Q%d", dt.year, (tonumber(iso_w) or 0) + 1, q), "周次与季度")
        return
    end

    -- 1c. 成对符号（OPPO 端上屏后光标自动回中）
    if lower == "p" or lower == "b" then
        emit(seg, "（）", "中文圆括号")
        emit(seg, "「」", "直角引号")
        emit(seg, "【】", "中文方括号")
        emit(seg, "《》", "书名号")
        emit(seg, "“”", "中文双引号")
        emit(seg, "()", "英文圆括号")
        emit(seg, "[]", "英文方括号")
        emit(seg, "{}", "英文花括号")
        return
    end

    -- 1d. UUID v4 / NanoID / 短 Hex ID
    if lower == "uuid" or lower == "id" then
        reseed()
        local u = gen_uuid4()
        local nanoid_chars = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_-"
        emit(seg, u, "UUID v4 (小写)")
        emit(seg, u:upper(), "UUID v4 (大写)")
        emit(seg, rand_str(nanoid_chars, 21), "21位 NanoID")
        emit(seg, rand_str("0123456789abcdef", 12), "12位短 Hex ID")
        return
    end

    -- 1e. Hex 颜色转换（#RGB 或 #RRGGBB -> RGB / HSL / Flutter Color）
    local hex3 = lower:match("^#([0-9a-f][0-9a-f][0-9a-f])$")
    local hex6 = lower:match("^#([0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f])$")
    if hex3 or hex6 then
        local h = hex6 or (hex3:sub(1,1):rep(2) .. hex3:sub(2,2):rep(2) .. hex3:sub(3,3):rep(2))
        local r = tonumber(h:sub(1, 2), 16)
        local g = tonumber(h:sub(3, 4), 16)
        local b = tonumber(h:sub(5, 6), 16)
        local hh, ss, ll = rgb_to_hsl(r, g, b)
        local upper_hex = "#" .. h:upper()
        emit(seg, upper_hex, string.format("rgb(%d,%d,%d) · hsl(%d°,%d%%,%d%%)", r, g, b, hh, ss, ll))
        emit(seg, string.format("rgb(%d, %d, %d)", r, g, b), "CSS RGB")
        emit(seg, "0xFF" .. h:upper(), "Flutter Color")
        return
    end

    -- 2. 随机强密码 / Token 生成器
    if lower == "pw" or lower == "pass" then
        reseed()
        local alnum = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"
        local strong = alnum .. "!@#$%^&*_-+="
        local hexchars = "0123456789abcdef"
        emit(seg, rand_str(strong, 16), "16位强密码")
        emit(seg, rand_str(alnum, 16), "16位字母数字")
        emit(seg, rand_str(hexchars, 32), "32位 Hex Token")
        emit(seg, rand_str(alnum, 8), "8位随机短码")
        return
    end

    -- 3. 世界时钟
    if lower == "tz" or lower == "world" then
        local utc = os.time()
        emit(seg, os.date("!%Y-%m-%d %H:%M", utc + 8 * 3600), "上海 CST (UTC+8)")
        emit(seg, os.date("!%Y-%m-%d %H:%M UTC", utc), "UTC 协调世界时")
        emit(seg, os.date("!%Y-%m-%d %H:%M", utc - 8 * 3600), "美西 PST (UTC-8)")
        emit(seg, os.date("!%Y-%m-%d %H:%M", utc - 5 * 3600), "美东 EST (UTC-5)")
        emit(seg, os.date("!%Y-%m-%d %H:%M", utc + 9 * 3600), "东京 JST (UTC+9)")
        emit(seg, os.date("!%Y-%m-%d %H:%M", utc), "伦敦 GMT (UTC+0)")
        return
    end

    -- 4. 精选颜文字
    if lower == "k" or lower == "km" then
        emit(seg, "¯\\_(ツ)_/¯", "摊手")
        emit(seg, "ヾ(≧▽≦*)o", "开心")
        emit(seg, "(╯°□°）╯︵ ┻━┻", "掀桌")
        emit(seg, "(つ´ω`)つ", "抱抱")
        emit(seg, "(；一_一)", "无语")
        emit(seg, "QAQ", "委屈")
        emit(seg, "orz", "跪服")
        return
    end

    -- 5. 常用效率符号（dTs / odtf / odtsym；odts 留给 typing_stats 打字战报）
    if (lower == "s" and input:sub(1, 2) == "dT") or lower == "sym" or lower == "f" then
        emit(seg, "→", "右箭头")
        emit(seg, "←", "左箭头")
        emit(seg, "↑", "上箭头")
        emit(seg, "↓", "下箭头")
        emit(seg, "✓", "对勾")
        emit(seg, "✗", "叉号")
        emit(seg, "✅", "已完成")
        emit(seg, "⚠️", "警告")
        emit(seg, "★", "星标")
        emit(seg, "·", "中点")
        return
    end

    -- 6. 趣味随机（骰子/硬币/随机数）
    if lower == "dice" then
        reseed()
        local faces = { "⚀ 1", "⚁ 2", "⚂ 3", "⚃ 4", "⚄ 5", "⚅ 6" }
        local r = math.random(1, 6)
        emit(seg, faces[r], "掷骰子")
        emit(seg, tostring(r), "点数")
        return
    end
    if lower == "coin" then
        reseed()
        local r = math.random(1, 2)
        emit(seg, r == 1 and "正面" or "反面", "抛硬币")
        return
    end
    if lower == "rand" then
        reseed()
        emit(seg, tostring(math.random(1, 100)), "1–100 随机数")
        emit(seg, tostring(math.random(100000, 999999)), "6位随机数字")
        return
    end

    -- 7. 十六进制 -> 十进制 / 二进制
    local hex = lower:match("^0x([0-9a-f]+)$") or lower:match("^x([0-9a-f]+)$")
    if hex then
        local n = tonumber(hex, 16)
        if n then
            emit(seg, string.format("%d", n), "十进制")
            if n <= 0xFFFFFFFF then
                emit(seg, "0b" .. to_bin(n), "二进制")
            end
            emit(seg, string.format("0o%o", n), "八进制")
        end
        return
    end

    -- 8. 二进制 -> 十进制 / 十六进制
    local bin = lower:match("^b([01]+)$")
    if bin then
        local n = tonumber(bin, 2)
        if n then
            emit(seg, string.format("%d", n), "十进制")
            emit(seg, string.format("0x%X", n), "十六进制")
            emit(seg, string.format("0o%o", n), "八进制")
        end
        return
    end

    -- 9. 存储单位换算 (dT1024m / dT2g / dT512k / dT4096b / dT1.5t)
    local sz_num, sz_unit = lower:match("^([0-9]+%.?[0-9]*)([bkmgt])$")
    if sz_num and sz_unit then
        local v = tonumber(sz_num)
        if v then
            local mult = { b = 1, k = 1024, m = 1024^2, g = 1024^3, t = 1024^4 }
            local bytes = v * mult[sz_unit]
            if sz_unit ~= "g" and bytes >= 1024^2 then
                emit(seg, fmt_num(bytes / 1024^3) .. " GiB", "二进制 GiB")
            end
            if sz_unit ~= "m" and bytes >= 1024 then
                emit(seg, fmt_num(bytes / 1024^2) .. " MiB", "二进制 MiB")
            end
            if sz_unit ~= "k" and bytes < 1024^3 then
                emit(seg, fmt_num(bytes / 1024) .. " KiB", "二进制 KiB")
            end
            emit(seg, string.format("%.0f B", bytes), "字节数")
            if bytes >= 1000^3 then
                emit(seg, fmt_num(bytes / 1000^3) .. " GB", "十进制 GB (硬盘标称)")
            elseif bytes >= 1000^2 then
                emit(seg, fmt_num(bytes / 1000^2) .. " MB", "十进制 MB")
            end
        end
        return
    end

    -- 10. 纯数字：10/13位时间戳解析；其他 -> 进制转换
    if body:match("^[0-9]+$") then
        local n = tonumber(body)
        if not n then return end
        if #body == 10 and n >= 946684800 and n <= 4102444800 then
            emit(seg, os.date("%Y-%m-%d %H:%M:%S", n), "时间戳 → 本地时间")
            emit(seg, os.date("%Y-%m-%dT%H:%M:%S+08:00", n), "ISO 8601")
            emit(seg, os.date("!%Y-%m-%d %H:%M:%S UTC", n), "UTC 时间")
            return
        elseif #body == 13 then
            local sec = n // 1000
            local ms = n % 1000
            if sec >= 946684800 and sec <= 4102444800 then
                emit(seg, string.format("%s.%03d", os.date("%Y-%m-%d %H:%M:%S", sec), ms), "毫秒时间戳 → 本地时间")
                emit(seg, os.date("%Y-%m-%d %H:%M:%S", sec), "本地时间 (秒)")
                emit(seg, os.date("!%Y-%m-%d %H:%M:%S UTC", sec), "UTC 时间")
                return
            end
        end
        emit(seg, string.format("0x%X", n), "十六进制")
        if n <= 0xFFFFFFFF then
            emit(seg, "0b" .. to_bin(n), "二进制")
        end
        emit(seg, string.format("0o%o", n), "八进制")
    end
end

return translator
