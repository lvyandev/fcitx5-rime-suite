-- 三端统一 💡 交互式快捷命令面板处理器：
-- 1) 空闲态敲 / 直接打开命令面板（紧跟 : 或 / 时放行，避免影响 https://）
-- 2) 处于 / 开头命令态时，安全接管 = / ? / / / - / _ / . / # 等符号进入 ctx.input，避免被 punctuator 截断
-- 3) 选中面板项（键盘 1-9/空格/回车 或 手机点选/鼠标点击）自动替换为对应触发前缀（如 /em/、/sym/、/=、dT）
local shared = require("cmd_palette.shared")
local FILL_MAP = shared.FILL_MAP

local processor = {}

local SEL_INDEX = {
    ["1"] = 0, ["2"] = 1, ["3"] = 2, ["4"] = 3, ["5"] = 4,
    ["6"] = 5, ["7"] = 6, ["8"] = 7, ["9"] = 8,
    ["semicolon"] = 1, ["apostrophe"] = 2,
}

local function is_slash(repr)
    return repr == "slash" or repr == "/"
end

local function is_equal(repr)
    return repr == "equal" or repr == "="
end

local function is_question(repr)
    return repr == "question" or repr == "Shift+question" or repr == "?"
end

local function is_palette_input(inp)
    return inp == "/" or inp == "/?" or inp == "/h" or inp == "/help"
        or inp == "dT" or inp == "oai" or inp == "ofy"
end

function processor.init(env)
    env._filling = false
    env._select_conn = env.engine.context.select_notifier:connect(function(ctx)
        if env._filling then return end
        local text = ctx:get_commit_text() or ""
        local fill = FILL_MAP[text]
        if fill then
            env._filling = true
            pcall(function()
                ctx:clear()
                ctx:push_input(fill)
            end)
            env._filling = false
        end
    end)
end

function processor.fini(env)
    if env._select_conn then
        pcall(function() env._select_conn:disconnect() end)
        env._select_conn = nil
    end
end

function processor.func(key, env)
    if key:release() then return 2 end
    if key:ctrl() or key:alt() or key:super() then return 2 end

    local ctx = env.engine.context
    local repr = key:repr()

    -- 1. 空闲态按 / ：弹出 💡 快捷命令面板（但紧跟 : 或 / 如 https:// 时直接放行）
    if not ctx:is_composing() and not ctx:has_menu() then
        if is_slash(repr) then
            local latest = ""
            pcall(function() latest = ctx.commit_history:latest_text() or "" end)
            if latest:sub(-1) == ":" or latest:sub(-1) == "/" then
                return 2
            end
            ctx:push_input("/")
            return 1
        end
        return 2
    end

    local inp = ctx.input or ""

    -- 2. 处于 / 开头命令态时，接管特殊触发符，防止被 punctuator 提前打断
    if inp == "/" then
        if is_equal(repr) then
            ctx:push_input("=")
            return 1
        elseif is_question(repr) then
            ctx:push_input("?")
            return 1
        elseif is_slash(repr) then
            -- 连续敲两次 / 直接上屏 //（注释/URL 极顺手）
            env.engine:commit_text("//")
            ctx:clear()
            return 1
        end
    elseif inp:sub(1, 1) == "/" and inp:sub(1, 2) ~= "/=" then
        if is_slash(repr) then
            ctx:push_input("/")
            return 1
        elseif repr == "minus" or repr == "-" then
            ctx:push_input("-")
            return 1
        elseif repr == "underscore" or repr == "Shift+underscore" or repr == "_" then
            ctx:push_input("_")
            return 1
        elseif repr == "period" or repr == "." then
            ctx:push_input(".")
            return 1
        elseif is_question(repr) and (inp:sub(1, 3) == "/em" or inp:sub(1, 4) == "/sym") then
            ctx:push_input("?")
            return 1
        end
    elseif inp == "dT" and (repr == "numbersign" or repr == "Shift+numbersign" or repr == "#") then
        ctx:push_input("#")
        return 1
    elseif (inp:sub(1, 3) == "oai" or inp:sub(1, 3) == "ofy") and #inp >= 3 then
        -- 在 oai / ofy 模式下，数字键直接写入输入串（如查8080端口、找100M文件），绝不触发候选选词
        local digit = repr:match("^([0-9])$") or repr:match("^KP_([0-9])$")
        if digit then
            ctx:push_input(digit)
            return 1
        end
    end

    -- 3. 面板菜单激活时：键盘选词直接切入对应命令前缀
    if ctx:has_menu() and is_palette_input(inp) then
        local cand = nil
        if repr == "space" or repr == "Return" or repr == "KP_Enter" then
            cand = ctx:get_selected_candidate()
        elseif SEL_INDEX[repr] ~= nil then
            local seg = ctx.composition and not ctx.composition:empty() and ctx.composition:back() or nil
            if seg and seg.menu then
                local page_size = env.engine.schema.page_size or 5
                local page_no = math.floor((seg.selected_index or 0) / page_size)
                local idx = page_no * page_size + SEL_INDEX[repr]
                cand = seg.menu:get_candidate_at(idx)
            end
        end
        if cand and cand.type == "cmd_palette" then
            local fill = FILL_MAP[cand.text]
            if fill then
                env._filling = true
                ctx:clear()
                ctx:push_input(fill)
                env._filling = false
                return 1
            end
        end
    end

    return 2
end

return processor
