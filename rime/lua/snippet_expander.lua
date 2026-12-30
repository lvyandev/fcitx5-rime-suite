-- 三端同步「动态变量文本片段」展开器（Text Expander）：
-- 触发：中文态输入 os 查看全部模板，或 os<短码>（如 osmd / oscode / oswk / ospr / osbug / osmeet / osdone）
-- 动态变量：{{date}} {{time}} {{datetime}} {{weekday}} {{ts}} {{clipboard}}，支持 \n 换行
-- 模板源：<user_data_dir>/rime_templates.txt（三端 WebDAV 自动同步，无需重新部署即时热重载）
local M = {}

local WEEKDAYS = { "星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六" }

local BUILTIN_SNIPPETS = {
    { key = "md", title = "Markdown 链接", tpl = "[标题]({{clipboard}})" },
    { key = "code", title = "代码块包裹剪贴板", tpl = "```\n{{clipboard}}\n```" },
    { key = "quote", title = "引用块包裹剪贴板", tpl = "> {{clipboard}}" },
    { key = "wk", title = "今日工作记录", tpl = "### {{date}}（{{weekday}}）\n- 已完成：\n- 进行中：\n- 待跟进：" },
    { key = "pr", title = "PR / 变更说明", tpl = "## 背景\n- \n\n## 改动\n- \n\n## 验证\n- " },
    { key = "bug", title = "Bug 排查记录", tpl = "【现象】\n【复现】\n【根因】\n【修复】" },
    { key = "meet", title = "会议纪要框架", tpl = "【会议纪要 {{date}} {{time}}】\n参会：\n结论：\n待办：" },
    { key = "done", title = "验收完成回复", tpl = "已部署并实测验证通过（{{date}} {{time}}），请复核。" },
}

local function get_user_dir()
    if rime_api and rime_api.get_user_data_dir then
        return rime_api.get_user_data_dir() or ""
    end
    return ""
end

local function read_cached_clipboard(udir)
    local paths = {}
    if udir and #udir > 0 then
        paths[#paths + 1] = udir .. "/clip_latest.txt"
    end
    paths[#paths + 1] = "/tmp/fcitx5-clip-latest.txt"
    for _, p in ipairs(paths) do
        local f = io.open(p, "rb")
        if f then
            local content = f:read(4096) or ""
            f:close()
            content = content:gsub("^%s+", ""):gsub("%s+$", "")
            if #content > 0 then
                return content
            end
        end
    end
    return ""
end

local function expand_template(tpl, udir)
    local now = os.time()
    local t = os.date("*t", now)
    local date_s = os.date("%Y-%m-%d", now)
    local time_s = os.date("%H:%M", now)
    local dt_s = os.date("%Y-%m-%d %H:%M", now)
    local wd_s = WEEKDAYS[t.wday] or ""
    local ts_s = tostring(now)
    local clip_s = nil

    local out = tpl:gsub("\\n", "\n"):gsub("\\t", "\t")
    out = out:gsub("{{([a-z_]+)}}", function(var)
        if var == "date" then return date_s
        elseif var == "time" then return time_s
        elseif var == "datetime" then return dt_s
        elseif var == "weekday" then return wd_s
        elseif var == "ts" then return ts_s
        elseif var == "clipboard" then
            if clip_s == nil then clip_s = read_cached_clipboard(udir) end
            return clip_s
        end
        return "{{" .. var .. "}}"
    end)
    return out
end

local function load_snippets(udir)
    local items = {}
    local seen = {}
    if udir and #udir > 0 then
        local f = io.open(udir .. "/rime_templates.txt", "rb")
        if f then
            for line in f:lines() do
                local s = line:gsub("\r$", "")
                if #s > 0 and s:sub(1, 1) ~= "#" then
                    local k, title, tpl = s:match("^([^\t]+)\t([^\t]+)\t(.+)$")
                    if k and tpl then
                        k = k:lower():gsub("%s+", "")
                        if #k > 0 and not seen[k] then
                            seen[k] = true
                            items[#items + 1] = { key = k, title = title, tpl = tpl }
                        end
                    end
                end
            end
            f:close()
        end
    end
    for _, b in ipairs(BUILTIN_SNIPPETS) do
        if not seen[b.key] then
            seen[b.key] = true
            items[#items + 1] = b
        end
    end
    return items
end

function M.init(env)
    env._udir = get_user_dir()
    env._snippets = load_snippets(env._udir)
    env._last_reload = os.time()
end

function M.func(input, seg, env)
    if input:sub(1, 2) ~= "os" then return end
    if not input:match("^os[a-z0-9_]*$") then return end

    -- 每 5 秒懒重载一次 rime_templates.txt，编辑或 NAS 同步后即时生效无需重新部署
    local now = os.time()
    if (now - (env._last_reload or 0)) >= 5 then
        env._snippets = load_snippets(env._udir)
        env._last_reload = now
    end

    local query = input:sub(3):lower()
    local exact = {}
    local prefix = {}
    local contains = {}

    for _, item in ipairs(env._snippets) do
        if query == "" then
            prefix[#prefix + 1] = item
        elseif item.key == query then
            exact[#exact + 1] = item
        elseif item.key:sub(1, #query) == query then
            prefix[#prefix + 1] = item
        elseif item.key:find(query, 1, true) or item.title:lower():find(query, 1, true) then
            contains[#contains + 1] = item
        end
    end

    local ordered = {}
    for _, list in ipairs({ exact, prefix, contains }) do
        for _, item in ipairs(list) do
            ordered[#ordered + 1] = item
        end
    end

    for _, item in ipairs(ordered) do
        local expanded = expand_template(item.tpl, env._udir)
        local comment = string.format("⚡ os%s · %s", item.key, item.title)
        local cand = Candidate("snippet", seg.start, seg._end, expanded, comment)
        cand.quality = (item.key == query) and 99999 or 90000
        yield(cand)
    end
end

return M
