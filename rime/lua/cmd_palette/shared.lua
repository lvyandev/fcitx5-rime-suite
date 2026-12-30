-- 三端统一 💡 交互式快捷命令面板共享数据与安全计算器（精简紧凑版，PC 横向候选条零占屏）
local M = {}

M.PALETTE_ITEMS = {
    { text = "😀表情", comment = "/em/",  fill = "/em/" },
    { text = "✨符号", comment = "/sym/", fill = "/sym/" },
    { text = "🧮计算", comment = "/=",    fill = "/=" },
    { text = "🌐译英", comment = "ofy",   fill = "ofy" },
    { text = "🤖命令", comment = "oai",   fill = "oai" },
    { text = "🛠工具", comment = "dT",    fill = "dT" },
    { text = "⚡模板", comment = "os",    fill = "os" },
    { text = "🔐密码", comment = "/mima", fill = "/mima" },
    { text = "💰大写", comment = "R",     fill = "R" },
    { text = "📅假日", comment = "djr",   fill = "djr" },
}

M.DT_GUIDE = {
    { text = "📅明昨周次", comment = "dTdate", fill = "dTdate" },
    { text = "🌍时区",     comment = "dTtz",   fill = "dTtz" },
    { text = "🕘历史",     comment = "dTh",    fill = "dTh" },
    { text = "📊战报",     comment = "dTstat", fill = "dTstat" },
    { text = "🔐密码",     comment = "dTpw",   fill = "dTpw" },
    { text = "🎨颜色",     comment = "dT#",    fill = "dT#" },
    { text = "🔢进制",     comment = "dT0x",   fill = "dT0x" },
}

M.FILL_MAP = {
    ["🤖打双拼描述需求"] = "oai",
    ["🌐打双拼写中文"] = "ofy",
    ["⏰时间"] = "dTnow",
    ["📅日期"] = "dTdate",
}
for _, it in ipairs(M.PALETTE_ITEMS) do M.FILL_MAP[it.text] = it.fill end
for _, it in ipairs(M.DT_GUIDE) do M.FILL_MAP[it.text] = it.fill end

function M.safe_eval_calc(expr)
    local clean = (expr or ""):gsub("%s+", "")
    if #clean == 0 then return nil end
    if clean:find("[^0-9.+%-%*/()^%%a-zA-Z,]") then return nil end
    local env = {
        abs = math.abs, ceil = math.ceil, floor = math.floor,
        sqrt = math.sqrt, sin = math.sin, cos = math.cos, tan = math.tan,
        log = math.log, exp = math.exp, max = math.max, min = math.min,
        pi = math.pi, e = math.exp(1),
        round = function(x, n)
            local p = 10 ^ (n or 0)
            return math.floor(x * p + 0.5) / p
        end,
    }
    local fn = load("return " .. clean, "calc", "t", env)
    if not fn then return nil end
    local ok, val = pcall(fn)
    if not ok or type(val) ~= "number" or val ~= val or val == math.huge or val == -math.huge then
        return nil
    end
    if math.abs(val - math.floor(val + 0.5)) < 1e-10 and math.abs(val) < 1e15 then
        return string.format("%d", math.floor(val + 0.5))
    end
    local s = string.format("%.8f", val):gsub("0+$", ""):gsub("%.$", "")
    return s
end

return M
