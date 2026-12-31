-- 数字标点智能 + 算式/工具前缀数字保护处理器（修复版）：
-- 1) 紧跟数字 0-9（含刚上屏的数字结尾词）后按 . 或 : 自动输出半角英文标点（3.14 / 10:30 / 192.168.1.10:8080）
-- 2) 紧跟 http/https/ssh/ftp/ws/wss/file 后按 : 自动输出半角 :
-- 3) 处于计算器 (/= 或 cC)、人民币大写 (R)、开发者箱 (dT) 输入态时，拦截 0-9 与运算符号直接追加进算式，彻底禁止被 selector 误选候选词！
local processor = {}
local spacer_ok, spacer_shared = pcall(require, "smart_cn_en_spacer.shared")
local function record_spacer_text(ctx, s)
    if spacer_ok and spacer_shared and spacer_shared.record_commit then
        spacer_shared.record_commit(ctx, s)
    end
end

local DIGITS = {
    ["0"] = "0", ["1"] = "1", ["2"] = "2", ["3"] = "3", ["4"] = "4",
    ["5"] = "5", ["6"] = "6", ["7"] = "7", ["8"] = "8", ["9"] = "9",
    ["KP_0"] = "0", ["KP_1"] = "1", ["KP_2"] = "2", ["KP_3"] = "3", ["KP_4"] = "4",
    ["KP_5"] = "5", ["KP_6"] = "6", ["KP_7"] = "7", ["KP_8"] = "8", ["KP_9"] = "9",
}

local CALC_EXTRA = {
    ["plus"] = "+", ["KP_Add"] = "+", ["Shift+plus"] = "+", ["+"] = "+",
    ["minus"] = "-", ["KP_Subtract"] = "-", ["-"] = "-",
    ["asterisk"] = "*", ["KP_Multiply"] = "*", ["Shift+asterisk"] = "*", ["*"] = "*",
    ["slash"] = "/", ["KP_Divide"] = "/", ["/"] = "/",
    ["period"] = ".", ["KP_Decimal"] = ".", ["."] = ".",
    ["parenleft"] = "(", ["Shift+parenleft"] = "(", ["("] = "(",
    ["parenright"] = ")", ["Shift+parenright"] = ")", [")"] = ")",
    ["asciicircum"] = "^", ["Shift+asciicircum"] = "^", ["^"] = "^",
    ["percent"] = "%", ["Shift+percent"] = "%", ["%"] = "%",
    ["comma"] = ",", [","] = ",",
}

local MODIFIERS = {
    ["Shift_L"] = true, ["Shift_R"] = true,
    ["Control_L"] = true, ["Control_R"] = true,
    ["Alt_L"] = true, ["Alt_R"] = true,
    ["Caps_Lock"] = true,
}

local URL_SCHEMES = {
    ["http"] = true, ["https"] = true, ["ssh"] = true,
    ["ftp"] = true, ["ws"] = true, ["wss"] = true, ["file"] = true,
}

function processor.init(env)
    env.last_digit_ts = 0
end

local function is_calc_input(inp)
    return inp:sub(1, 2) == "/=" or inp:sub(1, 2) == "cC"
end

local function is_num_tool_input(inp)
    return inp:match("^R[0-9.]*$") ~= nil or inp:match("^dT[0-9#a-zA-Z.]*$") ~= nil
end

function processor.func(key, env)
    if key:release() then return 2 end
    local ctx = env.engine.context
    local repr = key:repr()
    if MODIFIERS[repr] then
        return 2
    end

    -- 1. 工具前缀输入态：保护数字与算式运算符，防止被 selector 当选词键吃掉！
    if ctx:is_composing() then
        local inp = ctx.input or ""
        if is_calc_input(inp) then
            local ch = DIGITS[repr] or CALC_EXTRA[repr]
            if ch then
                ctx:push_input(ch)
                return 1
            end
            -- 算式里支持回车或空格直接上屏第 1 候选（结果）
            if (repr == "Return" or repr == "KP_Enter") and ctx:has_menu() then
                local cand = ctx:get_selected_candidate()
                if cand and cand.text and #cand.text > 0 then
                    env.engine:commit_text(cand.text)
                    ctx:clear()
                    return 1
                end
            end
            return 2
        elseif is_num_tool_input(inp) then
            local ch = DIGITS[repr]
            if ch or repr == "period" or repr == "KP_Decimal" then
                ctx:push_input(ch or ".")
                return 1
            end
            return 2
        end
        env.last_digit_ts = 0
        return 2
    end

    if ctx:has_menu() then
        env.last_digit_ts = 0
        return 2
    end

    -- 2. 空闲态输入数字：记录时间戳
    if DIGITS[repr] then
        env.last_digit_ts = os.time()
        return 2
    end

    -- 3. URL 协议后按 : -> 半角 :
    local is_colon = (repr == "colon" or repr == "Shift+colon" or repr == "Shift+semicolon" or repr == ":")
    local is_period = (repr == "period" or repr == "KP_Decimal" or repr == ".")

    local latest = ""
    local ok, lt = pcall(function() return ctx.commit_history:latest_text() end)
    if ok and lt then latest = lt end

    if is_colon and #latest > 0 then
        local clean = latest:gsub("^%s+", ""):lower()
        if URL_SCHEMES[clean] then
            env.engine:commit_text(":")
            record_spacer_text(ctx, ":")
            env.last_digit_ts = 0
            return 1
        end
    end

    -- 4. 数字后按 . 或 : -> 半角 . / :（同时检查按键时间戳与刚上屏内容末尾是否为数字）
    local now = os.time()
    local after_digit = (env.last_digit_ts > 0 and (now - env.last_digit_ts) <= 6)
        or (latest:find("[0-9]$") ~= nil)
    if after_digit then
        if is_period then
            env.engine:commit_text(".")
            record_spacer_text(ctx, ".")
            env.last_digit_ts = now
            return 1
        elseif is_colon then
            env.engine:commit_text(":")
            record_spacer_text(ctx, ":")
            env.last_digit_ts = now
            return 1
        end
    end

    env.last_digit_ts = 0
    return 2
end

return processor
