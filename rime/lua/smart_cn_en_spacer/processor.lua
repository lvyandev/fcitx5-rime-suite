-- 智能中英/中数混输原始上屏空格处理器：
-- 1) 补齐中文后按 Enter / Shift+Enter 上屏原始英文（如 mac / docker / agy / AI / fcitx）的前导空格
-- 2) 补齐中文后词库外无候选英文（如 agy）按 Space 或常用标点（, . ? ! ; :）上屏时的前导空格
-- 3) 补齐空闲态数字 0-9 的前后对称空格（测试 123 测试 / 测试 3.14 测试 / 测试 3D / 测试 v19 版本）
-- 4) 支持单次组词已确认中文段 + 尾部原始英文（如 woysmac 选「我用」后按 Enter -> 我用 mac）
-- 5) 空闲态空格/回车/Shift+Enter/Esc/退格/方向键/修饰键快捷键自动失效旧前文，彻底杜绝文首误插空格
local shared = require("smart_cn_en_spacer.shared")

local processor = {}

local MODIFIER_KEYS = {
    ["Shift_L"] = true, ["Shift_R"] = true,
    ["Control_L"] = true, ["Control_R"] = true,
    ["Alt_L"] = true, ["Alt_R"] = true,
    ["Super_L"] = true, ["Super_R"] = true,
    ["Meta_L"] = true, ["Meta_R"] = true,
    ["Caps_Lock"] = true,
}

local IDLE_DIGITS = {
    ["0"] = "0", ["1"] = "1", ["2"] = "2", ["3"] = "3", ["4"] = "4",
    ["5"] = "5", ["6"] = "6", ["7"] = "7", ["8"] = "8", ["9"] = "9",
    ["KP_0"] = "0", ["KP_1"] = "1", ["KP_2"] = "2", ["KP_3"] = "3", ["KP_4"] = "4",
    ["KP_5"] = "5", ["KP_6"] = "6", ["KP_7"] = "7", ["KP_8"] = "8", ["KP_9"] = "9",
}

local IDLE_INVALIDATE_KEYS = {
    ["space"] = true,
    ["Return"] = true, ["KP_Enter"] = true,
    ["Shift+Return"] = true, ["Shift+KP_Enter"] = true,
    ["Escape"] = true,
    ["BackSpace"] = true, ["Delete"] = true,
    ["Tab"] = true, ["ISO_Left_Tab"] = true,
    ["Left"] = true, ["Right"] = true, ["Up"] = true, ["Down"] = true,
    ["Home"] = true, ["End"] = true, ["Page_Up"] = true, ["Page_Down"] = true,
}

local SKIP_SEG_TAGS = {
    "prediction", "ai_cmd", "ai_translate", "cmd_palette",
    "quick_calc", "calculator", "emoji_search", "super_symbols",
    "random_tools", "dev_helper", "snippet_expander", "radical_lookup", "unicode",
    "number", "punct",
}

local PUNCT_COMMIT_KEYS = {
    ["comma"] = true, [","] = true,
    ["period"] = true, ["."] = true,
    ["question"] = true, ["Shift+question"] = true, ["?"] = true,
    ["exclam"] = true, ["Shift+exclam"] = true, ["!"] = true,
    ["semicolon"] = true, [";"] = true,
    ["colon"] = true, ["Shift+colon"] = true, [":"] = true,
}

local function is_enter_key(repr)
    return repr == "Return" or repr == "KP_Enter"
        or repr == "Shift+Return" or repr == "Shift+KP_Enter"
end

local function is_skipped_segment(ctx)
    local comp = ctx and ctx.composition
    if not comp or comp:empty() then return false end
    local seg = comp:back()
    if not seg then return false end
    for _, tag in ipairs(SKIP_SEG_TAGS) do
        if seg:has_tag(tag) then
            return true
        end
    end
    return false
end

function processor.init(env)
    env._spacer_commit_conn = env.engine.context.commit_notifier:connect(function(ctx)
        local ok, text = pcall(function() return ctx:get_commit_text() end)
        shared.record_commit(ctx, (ok and text) or "")
    end)
end

function processor.fini(env)
    if env._spacer_commit_conn then
        pcall(function() env._spacer_commit_conn:disconnect() end)
        env._spacer_commit_conn = nil
    end
end

function processor.func(key, env)
    if key:release() then return 2 end
    local ctx = env.engine.context
    local repr = key:repr()

    if MODIFIER_KEYS[repr] then
        return 2
    end

    if key:ctrl() or key:alt() or key:super() then
        if not ctx:is_composing() then
            shared.set_dirty(ctx)
        end
        return 2
    end

    -- 1. 空闲态处理
    if not ctx:is_composing() then
        -- 1a. 空闲态数字 0-9（无候选菜单时）：前文为汉字则自动补前导空格，并同步记录到 spacer 状态使后续汉字对称补空格
        local digit = IDLE_DIGITS[repr]
        if digit and not ctx:has_menu() then
            local prev = shared.get_history_prev(ctx)
            local out = shared.ends_with_cn(prev) and (" " .. digit) or digit
            env.engine:commit_text(out)
            shared.record_commit(ctx, out)
            return 1
        end
        -- 1b. 空格/回车/Shift+Enter/Esc/退格/方向键使旧前文失效，防止文首误插空格
        if IDLE_INVALIDATE_KEYS[repr] then
            shared.set_dirty(ctx)
        end
        return 2
    end

    -- 2. 组词态：跳过所有工具/命令/联想分段
    local inp = ctx.input or ""
    if #inp == 0 or is_skipped_segment(ctx) then
        return 2
    end

    local confirmed, tail_start = shared.confirmed_prefix_and_end(ctx)
    local raw_tail = inp:sub(tail_start + 1)
    if #raw_tail == 0 then
        return 2
    end

    local prev = (#confirmed > 0) and confirmed or shared.get_history_prev(ctx)

    -- 2a. Enter / Shift+Enter 原始上屏（中文后敲 mac/docker/agy/AI 按回车）
    if is_enter_key(repr) then
        local spaced_tail = shared.need_space(prev, raw_tail) and (" " .. raw_tail) or raw_tail
        if #confirmed > 0 or spaced_tail ~= raw_tail then
            local final_text = confirmed .. spaced_tail
            env.engine:commit_text(final_text)
            ctx:clear()
            shared.record_commit(ctx, final_text)
            return 1
        end
        return 2
    end

    -- 2b. 无候选词库外英文（如 agy）：按 Space 上屏时自动补前导空格
    if repr == "space" and not ctx:has_menu() then
        local spaced_tail = shared.need_space(prev, raw_tail) and (" " .. raw_tail) or raw_tail
        if #confirmed > 0 or spaced_tail ~= raw_tail then
            local final_text = confirmed .. spaced_tail
            env.engine:commit_text(final_text)
            ctx:clear()
            shared.record_commit(ctx, final_text)
            return 1
        end
        return 2
    end

    -- 2c. 无候选词库外英文直接接句读标点（如 我用 agy，/ 我用 agy。）：先带空格上屏英文再放行标点给 punctuator
    if PUNCT_COMMIT_KEYS[repr] and not ctx:has_menu() then
        local spaced_tail = shared.need_space(prev, raw_tail) and (" " .. raw_tail) or raw_tail
        if #confirmed > 0 or spaced_tail ~= raw_tail then
            local final_text = confirmed .. spaced_tail
            env.engine:commit_text(final_text)
            ctx:clear()
            shared.record_commit(ctx, final_text)
            return 2 -- kNoop：让紧随其后的 punctuator 继续输出全角标点
        end
    end

    return 2
end

return processor
