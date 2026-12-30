-- 以词定字（修复版：支持第 1~N 任意选中候选、长句截断保留剩余拼音，兼容 bracketleft/[ 与 bracketright/]）
local select = {}

function select.init(env)
    local config = env.engine.schema.config
    env.first_key = config:get_string("key_binder/select_first_character") or "bracketleft"
    env.last_key = config:get_string("key_binder/select_last_character") or "bracketright"
end

local function is_first_key(repr, cfg)
    return repr == cfg or repr == "bracketleft" or repr == "["
end

local function is_last_key(repr, cfg)
    return repr == cfg or repr == "bracketright" or repr == "]"
end

local function first_utf8_char(s)
    if not s or #s == 0 then return "" end
    local off = utf8.offset(s, 2)
    return off and s:sub(1, off - 1) or s
end

local function last_utf8_char(s)
    if not s or #s == 0 then return "" end
    local off = utf8.offset(s, -1)
    return off and s:sub(off) or s
end

function select.func(key, env)
    if key:release() then return 2 end
    local ctx = env.engine.context
    if not ctx:has_menu() then return 2 end

    local repr = key:repr()
    local take_first = is_first_key(repr, env.first_key)
    local take_last = (not take_first) and is_last_key(repr, env.last_key)
    if not take_first and not take_last then
        return 2
    end

    local cand = ctx:get_selected_candidate()
    if not cand or not cand.text or #cand.text == 0 then
        return 2
    end

    local lead, body = cand.text:match("^(%s*)(.*)$")
    if not body or #body == 0 then return 2 end
    local picked = take_first and first_utf8_char(body) or last_utf8_char(body)
    if #picked == 0 then return 2 end
    local chosen = (lead or "") .. picked

    local input = ctx.input or ""
    local cand_end = cand._end or #input
    -- 提取当前候选之前已确认的中文段（长句场景）
    local confirmed = ""
    local comp = ctx.composition
    if comp and not comp:empty() then
        local segs = comp:toSegmentation()
        if segs then
            local ok, text = pcall(function() return comp:get_commit_text() end)
            if ok and text then
                -- 若候选正好在 commit_text 末尾，截取它之前的已确认前缀
                local pos = text:find(cand.text, 1, true)
                if pos and pos > 1 then
                    confirmed = text:sub(1, pos - 1)
                end
            end
        end
    end

    local rest = ""
    if cand_end < #input then
        rest = input:sub(cand_end + 1)
    end

    env.engine:commit_text(confirmed .. chosen)
    ctx:clear()
    if #rest > 0 then
        ctx:push_input(rest)
    end
    return 1
end

return select
