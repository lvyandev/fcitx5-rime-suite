-- 不占候选位的超级提示条（借鉴万象 super_tips.lua：在辅助栏显示 💡 提示，按 Tab 直接上屏，平时零占用）
local M = {}

local TIPS_CACHE = nil

local function is_android_env()
    local udir = (rime_api and rime_api.get_user_data_dir and rime_api.get_user_data_dir()) or ""
    local dist = (rime_api and rime_api.get_distribution_code_name and rime_api.get_distribution_code_name()) or ""
    return udir:find("/Android/data/", 1, true) ~= nil
        or udir:find("/data/user/", 1, true) ~= nil
        or udir:find("/sdcard/", 1, true) ~= nil
        or udir:find("/storage/", 1, true) ~= nil
        or dist:lower():find("android", 1, true) ~= nil
end

local function load_tips()
    if TIPS_CACHE then return TIPS_CACHE end
    local tbl = {}
    local path = rime_api.get_user_data_dir() .. "/lua/data/super_tips.txt"
    local f = io.open(path, "r")
    if f then
        for line in f:lines() do
            local s = line:match("[^\r\n]+")
            if s and s:sub(1, 1) ~= "#" then
                local k, disp, val = s:match("^([^\t]+)\t([^\t]+)\t(.+)$")
                if k and disp and val then
                    tbl[k] = { display = disp, value = val }
                end
            end
        end
        f:close()
    end
    TIPS_CACHE = tbl
    return tbl
end

local function update_prompt(env, ctx)
    env._active_tip = nil
    if not ctx:is_composing() or not ctx.input or #ctx.input == 0 then
        return
    end
    local seg = ctx.composition:back()
    if not seg then return end

    -- ofy 实时译英前缀 / oai 实时 AI 命令生成前缀：供 Mac WebPanel AI 插件实时捕获
    if ctx.input:sub(1, 3) == "ofy" then
        seg.prompt = " 〔🌐 译英〕"
        return
    elseif ctx.input:sub(1, 3) == "oai" then
        seg.prompt = " 〔🤖 AI命令〕"
        return
    end

    -- 已有特殊功能提示（如 〔🌐 译英〕、〔拆字〕、熔断提示）时不覆盖
    local existing = seg.prompt or ""
    if existing ~= "" and not existing:find("💡", 1, true) then
        return
    end

    -- 手机端无物理 Tab 键，不显示「💡 ... · Tab上屏」提示，保持预编辑栏清爽
    if env.is_android then
        if existing:find("💡", 1, true) then
            seg.prompt = ""
        end
        return
    end

    local tips = env.tips
    local tip = tips[ctx.input] or tips[ctx.input:lower()]
    if not tip and ctx:has_menu() then
        local cand = ctx:get_selected_candidate()
        if cand and cand.text then
            tip = tips[cand.text]
        end
    end

    if tip then
        env._active_tip = tip
        seg.prompt = " 〔💡 " .. tip.display .. " · Tab上屏〕"
    elseif existing:find("💡", 1, true) then
        seg.prompt = ""
    end
end

function M.init(env)
    env.is_android = is_android_env()
    env.tips = env.is_android and {} or load_tips()
    env._active_tip = nil
    local ctx = env.engine.context
    env._update_conn = ctx.update_notifier:connect(function(c)
        update_prompt(env, c)
    end)
    env._select_conn = ctx.select_notifier:connect(function(c)
        update_prompt(env, c)
    end)
end

function M.fini(env)
    if env._update_conn then
        env._update_conn:disconnect()
        env._update_conn = nil
    end
    if env._select_conn then
        env._select_conn:disconnect()
        env._select_conn = nil
    end
    env._active_tip = nil
end

function M.func(key, env)
    if key:release() or key:ctrl() or key:alt() or key:super() then
        return 2
    end
    if key:repr() ~= "Tab" then
        return 2
    end
    local ctx = env.engine.context
    local tip = env._active_tip
    if tip and ctx:is_composing() and ctx.input and #ctx.input > 0 then
        env._active_tip = nil
        env.engine:commit_text(tip.value)
        ctx:clear()
        return 1
    end
    return 2
end

return M
