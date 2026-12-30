-- 超长编码熔断保护（防止误触乱敲字母导致 366MB 语法模型穷举分词卡顿）
local M = {}

local MAX_LEN = 32

local function is_exempt(input)
    if #input == 0 then return true end
    local c1 = input:sub(1, 1)
    if c1 == "/" or c1 == "~" or c1 == "U" or c1 == "V" or c1 == "R" or c1 == "N" then
        return true
    end
    local c2 = input:sub(1, 2)
    if c2 == "--" or c2 == "dT" or c2 == "cC" or c2 == "uU" or c2 == "os" then
        return true
    end
    local c3 = input:sub(1, 3)
    if c3 == "odt" or c3 == "ofy" or c3 == "oai" then
        return true
    end
    if input:match("^https?://") or input:match("^ssh:") or input:match("^ftp:") or input:match("^wss?:") then
        return true
    end
    -- URL / 邮箱 / 变量名 / 路径包含特殊分隔符时豁免
    if input:find("[._@:/-]") then
        return true
    end
    return false
end

function M.func(key, env)
    if key:release() or key:ctrl() or key:alt() or key:super() then
        return 2
    end
    local kc = key.keycode
    local is_alpha = (kc >= 0x41 and kc <= 0x5A) or (kc >= 0x61 and kc <= 0x7A)
    if not is_alpha then
        return 2
    end

    local ctx = env.engine.context
    if not ctx:is_composing() then
        return 2
    end

    local input = ctx.input or ""
    if #input >= MAX_LEN and not is_exempt(input) then
        local seg = ctx.composition:back()
        if seg then
            seg.prompt = " 〔编码已达上限，请上屏或 Esc 清除〕"
        end
        return 1
    end
    return 2
end

return M
