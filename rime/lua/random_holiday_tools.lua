-- 快捷生成器（#3，借鉴万象 random_tools.lua + shijian.lua）
--   /mima   -> 8/12/16/20 位防混淆随机密码（排除 0O1lI）
--   /mimas  -> 10/12/16/20 位含特殊符号高强度密码
--   /uuid7  -> RFC 9562 时间有序 UUIDv7（小写 / 大写）
--   /ulid   -> Crockford Base32 26 位有序 ULID
--   djr     -> 距离下一个主要法定节假日 / 节点倒计时（精准覆盖 2026-2029）
local COUNTER = 0
local SEEDED = false

local function ensure_seed()
    COUNTER = COUNTER + 1
    if not SEEDED then
        SEEDED = true
        local s = os.time() + math.floor((os.clock() or 0) * 1000000)
        math.randomseed(s)
        for _ = 1, 8 do math.random() end
    end
end

local UPPER = "ABCDEFGHJKLMNPQRSTUVWXYZ"
local LOWER = "abcdefghijkmnopqrstuvwxyz"
local DIGIT = "23456789"
local SPEC = "!@#$%^&*_-+"
local ALNUM = UPPER .. LOWER .. DIGIT
local ALL = ALNUM .. SPEC
local CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

local function rand_char(pool)
    local idx = math.random(1, #pool)
    return pool:sub(idx, idx)
end

local function gen_password(len, with_spec)
    ensure_seed()
    local chars = {
        rand_char(UPPER),
        rand_char(LOWER),
        rand_char(DIGIT),
    }
    local pool = with_spec and ALL or ALNUM
    if with_spec then
        chars[#chars + 1] = rand_char(SPEC)
    end
    while #chars < len do
        chars[#chars + 1] = rand_char(pool)
    end
    -- Fisher-Yates shuffle
    for i = #chars, 2, -1 do
        local j = math.random(1, i)
        chars[i], chars[j] = chars[j], chars[i]
    end
    return table.concat(chars)
end

local function gen_uuid7()
    ensure_seed()
    local ms = os.time() * 1000 + math.floor(((os.clock() or 0) * 1000 + COUNTER * 13) % 1000)
    local hi32 = math.floor(ms / 65536)
    local lo16 = ms % 65536
    local r12 = math.random(0, 4095)
    local ver_rand = 0x7000 + r12
    local var_hi = 0x8000 + math.random(0, 0x3FFF)
    local r48_a = math.random(0, 0xFFFF)
    local r48_b = math.random(0, 0xFFFF)
    local r48_c = math.random(0, 0xFFFF)
    return string.format(
        "%08x-%04x-%04x-%04x-%04x%04x%04x",
        hi32, lo16, ver_rand, var_hi, r48_a, r48_b, r48_c
    )
end

local function gen_ulid()
    ensure_seed()
    local ms = os.time() * 1000 + math.floor(((os.clock() or 0) * 1000 + COUNTER * 17) % 1000)
    local tchars = {}
    local v = ms
    for i = 10, 1, -1 do
        local rem = v % 32
        tchars[i] = CROCKFORD:sub(rem + 1, rem + 1)
        v = math.floor(v / 32)
    end
    local rchars = {}
    for i = 1, 16 do
        local idx = math.random(1, 32)
        rchars[i] = CROCKFORD:sub(idx, idx)
    end
    return table.concat(tchars) .. table.concat(rchars)
end

-- 2026-2029 主要节假日（含农历换算公历日期）
local HOLIDAYS = {
    { 2026, 1, 1, "元旦" }, { 2026, 2, 17, "春节" }, { 2026, 4, 5, "清明节" },
    { 2026, 5, 1, "劳动节" }, { 2026, 6, 19, "端午节" }, { 2026, 9, 25, "中秋节" },
    { 2026, 10, 1, "国庆节" }, { 2026, 12, 25, "圣诞节" },
    { 2027, 1, 1, "元旦" }, { 2027, 2, 6, "春节" }, { 2027, 4, 5, "清明节" },
    { 2027, 5, 1, "劳动节" }, { 2027, 6, 9, "端午节" }, { 2027, 9, 15, "中秋节" },
    { 2027, 10, 1, "国庆节" }, { 2027, 12, 25, "圣诞节" },
    { 2028, 1, 1, "元旦" }, { 2028, 1, 26, "春节" }, { 2028, 4, 4, "清明节" },
    { 2028, 5, 1, "劳动节" }, { 2028, 5, 28, "端午节" }, { 2028, 10, 1, "国庆节" },
    { 2028, 10, 3, "中秋节" }, { 2028, 12, 25, "圣诞节" },
    { 2029, 1, 1, "元旦" }, { 2029, 2, 13, "春节" }, { 2029, 4, 4, "清明节" },
    { 2029, 5, 1, "劳动节" }, { 2029, 6, 16, "端午节" }, { 2029, 9, 22, "中秋节" },
    { 2029, 10, 1, "国庆节" }, { 2029, 12, 25, "圣诞节" },
}

local function yield_holidays(seg)
    local now_t = os.date("*t")
    local today_mid = os.time({ year = now_t.year, month = now_t.month, day = now_t.day, hour = 0, min = 0, sec = 0 })
    local upcoming = {}
    for _, h in ipairs(HOLIDAYS) do
        local ht = os.time({ year = h[1], month = h[2], day = h[3], hour = 0, min = 0, sec = 0 })
        local diff = math.floor((ht - today_mid) / 86400 + 0.5)
        if diff >= 0 then
            upcoming[#upcoming + 1] = {
                name = h[4],
                date = string.format("%04d-%02d-%02d", h[1], h[2], h[3]),
                days = diff,
            }
        end
    end
    table.sort(upcoming, function(a, b) return a.days < b.days end)
    local count = math.min(5, #upcoming)
    for i = 1, count do
        local u = upcoming[i]
        local txt = (u.days == 0)
            and string.format("今天是%s（%s）", u.name, u.date)
            or string.format("距离%s还有 %d 天（%s）", u.name, u.days, u.date)
        local c = Candidate("holiday", seg.start, seg._end, txt, "节日倒计时")
        c.quality = 10000 - i
        yield(c)
    end
end

local function translator(input, seg, env)
    if input == "/mima" then
        for i, len in ipairs({ 12, 16, 8, 20 }) do
            local pw = gen_password(len, false)
            local c = Candidate("rand_pw", seg.start, seg._end, pw, len .. "位防混淆密码")
            c.quality = 10000 - i
            yield(c)
        end
    elseif input == "/mimas" then
        for i, len in ipairs({ 16, 12, 20, 10 }) do
            local pw = gen_password(len, true)
            local c = Candidate("rand_pw", seg.start, seg._end, pw, len .. "位含符号强密")
            c.quality = 10000 - i
            yield(c)
        end
    elseif input == "/uuid7" then
        local u = gen_uuid7()
        local c1 = Candidate("uuid7", seg.start, seg._end, u, "UUIDv7 有序")
        c1.quality = 10000
        yield(c1)
        local c2 = Candidate("uuid7", seg.start, seg._end, u:upper(), "UUIDv7 大写")
        c2.quality = 9999
        yield(c2)
    elseif input == "/ulid" then
        local u = gen_ulid()
        local c1 = Candidate("ulid", seg.start, seg._end, u, "ULID 26位有序")
        c1.quality = 10000
        yield(c1)
        local c2 = Candidate("ulid", seg.start, seg._end, u:lower(), "ULID 小写")
        c2.quality = 9999
        yield(c2)
    elseif input == "djr" then
        yield_holidays(seg)
    end
end

return translator
