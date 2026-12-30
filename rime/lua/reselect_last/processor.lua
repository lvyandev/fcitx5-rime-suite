-- 错选整词「一键撤回并重选」Rime 处理器（三端通用）：
-- 1) 每次中文上屏时，将原始小鹤双拼编码与实际字数写入 <user_data_dir>/last_commit.tsv（供 Mac Fcitx5Helper 与 OPPO 原生顶栏读取）
-- 2) macOS 空闲态按 Shift+BackSpace 或 Control+BackSpace（15 秒内）：写入 reselect_trigger.tsv 通知 Fcitx5Helper 自动退格删词并回填原双拼码重选；组词态 Control+BackSpace 仍透传为正常 back_syllable
local M = {}

local function get_user_dir()
    if rime_api and rime_api.get_user_data_dir then
        return rime_api.get_user_data_dir() or ""
    end
    return ""
end

local function is_android_env(udir)
    local dist = (rime_api and rime_api.get_distribution_code_name and rime_api.get_distribution_code_name()) or ""
    return udir:find("/Android/data/", 1, true) ~= nil
        or udir:find("/data/user/", 1, true) ~= nil
        or udir:find("/sdcard/", 1, true) ~= nil
        or dist:lower():find("android", 1, true) ~= nil
end

local function has_cn(s)
    return s ~= nil and s:find("[\228-\233][\128-\191][\128-\191]") ~= nil
end

local function is_clean_flypy_code(code)
    if not code or #code < 2 or #code > 24 then return false end
    if not code:match("^[a-z']+$") then return false end
    local c2 = code:sub(1, 2)
    local c3 = code:sub(1, 3)
    if c2 == "os" or c3 == "oai" or c3 == "ofy" or c3 == "oem" or c3 == "odt" then
        return false
    end
    return true
end

local function write_tsv(path, line)
    if not path or #path == 0 then return false end
    local f = io.open(path, "wb")
    if not f then return false end
    f:write(line)
    f:close()
    return true
end

function M.init(env)
    env._udir = get_user_dir()
    env._is_android = is_android_env(env._udir)
    env._last_input = ""
    env._last_commit_code = ""
    env._last_commit_text = ""
    env._last_commit_len = 0
    env._last_commit_ts = 0

    local ctx = env.engine.context
    env._upd_conn = ctx.update_notifier:connect(function(c)
        local inp = c.input or ""
        if #inp > 0 and is_clean_flypy_code(inp) then
            env._last_input = inp
        elseif #inp == 0 then
            -- Do not wipe immediately before commit_notifier runs; only clear when not committing
        end
    end)

    env._cmt_conn = ctx.commit_notifier:connect(function(c)
        pcall(function()
            local text = c:get_commit_text() or ""
            local raw = env._last_input or ""
            env._last_input = ""

            local hist = c.commit_history
            local back = hist and hist:back()
            local ctype = back and back.type or ""
            if ctype == "punct" or ctype == "raw" or ctype == "thru" then
                env._last_commit_ts = 0
                return
            end
            if not is_clean_flypy_code(raw) or not has_cn(text) then
                env._last_commit_ts = 0
                return
            end
            -- Compute exact UTF-8 character count (including any leading auto-space from smart_cn_en_spacer!)
            local char_len = utf8.len(text) or 0
            if char_len < 1 or char_len > 20 then
                env._last_commit_ts = 0
                return
            end
            local now = os.time()
            local safe_text = text:gsub("[\r\n\t]", " ")
            env._last_commit_code = raw
            env._last_commit_text = safe_text
            env._last_commit_len = char_len
            env._last_commit_ts = now

            if #env._udir > 0 then
                write_tsv(
                    env._udir .. "/last_commit.tsv",
                    string.format("%d\t%d\t%s\t%s\n", now, char_len, raw, safe_text)
                )
            end
        end)
    end)
end

function M.fini(env)
    if env._upd_conn then
        pcall(function() env._upd_conn:disconnect() end)
        env._upd_conn = nil
    end
    if env._cmt_conn then
        pcall(function() env._cmt_conn:disconnect() end)
        env._cmt_conn = nil
    end
end

function M.func(key, env)
    if key:release() then return 2 end
    local ctx = env.engine.context
    local repr = key:repr()

    if repr == "Escape" then
        env._last_input = ""
        return 2
    end

    if ctx:is_composing() then
        return 2
    end

    -- macOS 空闲态按 Shift+BackSpace 或 Control+BackSpace：15 秒内触发一键撤回重选
    if not env._is_android and (repr == "Shift+BackSpace" or repr == "Control+BackSpace") then
        local now = os.time()
        if env._last_commit_ts > 0
            and (now - env._last_commit_ts) <= 15
            and #env._last_commit_code >= 2
            and env._last_commit_len >= 1
            and #env._udir > 0
        then
            local line = string.format(
                "%d\t%d\t%s\t%s\n",
                now,
                env._last_commit_len,
                env._last_commit_code,
                env._last_commit_text
            )
            env._last_commit_ts = 0
            env._last_commit_code = ""
            env._last_commit_text = ""
            env._last_commit_len = 0
            if write_tsv(env._udir .. "/reselect_trigger.tsv", line) then
                return 1 -- kAccepted：吞掉原始退格，交由 Fcitx5Helper 精确退格并回填原编码
            end
        end
        return 2
    end

    -- 空闲态遇到光标移动/回车/删除等键，自动失效最近一次重选记录，防止误删别处文字
    if repr == "Return" or repr == "KP_Enter" or repr == "BackSpace" or repr == "Delete"
        or repr == "Left" or repr == "Right" or repr == "Up" or repr == "Down"
        or repr == "Home" or repr == "End" or repr == "Tab"
    then
        env._last_commit_ts = 0
    end

    return 2
end

return M
