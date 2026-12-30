-- 智能下一词联想处理器：
-- 1) 在 C++ predictor 之前拦截回车/退格/空格/标点/字母：先清联想再 kNoop 透传，杜绝「按两次回车发微信、按两次退格删字、按空格误上屏」
-- 2) 桌面端支持 Tab 快捷上屏第 1 联想词（1-5 仍由 Rime selector 选词），手机端直接点候选连点成句
-- 3) 静默学习你连续打出的「前词 -> 后词」，同步到三端 next_word_user.dat
local store = require("smart_predict.store")

local processor = {}

local PASS_THROUGH_KEYS = {
    ["Return"] = true, ["KP_Enter"] = true,
    ["BackSpace"] = true,
    ["space"] = true,
    ["comma"] = true, ["period"] = true,
    ["question"] = true, ["Shift+question"] = true,
    ["exclam"] = true, ["Shift+exclam"] = true,
    ["colon"] = true, ["Shift+colon"] = true,
    ["semicolon"] = true,
    ["apostrophe"] = true, ["quotedbl"] = true, ["Shift+quotedbl"] = true,
    ["parenleft"] = true, ["Shift+parenleft"] = true,
    ["parenright"] = true, ["Shift+parenright"] = true,
    ["bracketleft"] = true, ["bracketright"] = true,
    ["braceleft"] = true, ["Shift+braceleft"] = true,
    ["braceright"] = true, ["Shift+braceright"] = true,
    ["less"] = true, ["Shift+less"] = true,
    ["greater"] = true, ["Shift+greater"] = true,
    ["slash"] = true, ["backslash"] = true,
    ["minus"] = true, ["equal"] = true, ["plus"] = true,
    ["Shift+plus"] = true, ["underscore"] = true, ["Shift+underscore"] = true,
    ["Left"] = true, ["Right"] = true, ["Up"] = true, ["Down"] = true,
    ["Home"] = true, ["End"] = true, ["Delete"] = true,
}

local function is_prediction_active(ctx)
    local comp = ctx and ctx.composition
    if not comp or comp:empty() then return false end
    local seg = comp:back()
    return seg ~= nil and seg:has_tag("prediction")
end

local function dismiss_prediction(env)
    env.in_dismiss = true
    pcall(function()
        env.engine:process_key(KeyEvent("Escape"))
    end)
    env.in_dismiss = false
end

function processor.init(env)
    env.in_dismiss = false
    store.load()
    -- 自动按运行平台初始化下一词联想：Android 默认开启，macOS 默认关闭（仍可 Ctrl+Shift+L 手动切换）
    pcall(function()
        local udir = (rime_api and rime_api.get_user_data_dir and rime_api.get_user_data_dir()) or ""
        local dist = (rime_api and rime_api.get_distribution_code_name and rime_api.get_distribution_code_name()) or ""
        local is_android = udir:find("/Android/data/", 1, true) ~= nil
            or udir:find("/data/user/", 1, true) ~= nil
            or udir:find("/sdcard/", 1, true) ~= nil
            or dist:lower():find("android", 1, true) ~= nil
        env.engine.context:set_option("prediction", is_android)
    end)
    env.sp_conn = env.engine.context.commit_notifier:connect(function(ctx)
        pcall(function()
            local text = ctx:get_commit_text() or ""
            local now = os.time()
            local hist = ctx.commit_history
            local back = hist and hist:back()
            local ctype = back and back.type or ""
            if ctype == "punct" or ctype == "raw" or ctype == "thru" then
                store.last_commit = ""
                store.last_commit_ts = 0
                return
            end
            -- Trim leading auto-inserted space from smart_cn_en_spacer
            local clean = text:gsub("^%s+", ""):gsub("%s+$", "")
            if #clean > 0 then
                if #store.last_commit > 0 and (now - store.last_commit_ts) <= 15 then
                    store.learn(store.last_commit, clean)
                end
                store.last_commit = clean
                store.last_commit_ts = now
            end
        end)
    end)
end

function processor.fini(env)
    if env.sp_conn then
        pcall(function() env.sp_conn:disconnect() end)
        env.sp_conn = nil
    end
end

function processor.func(key, env)
    if env.in_dismiss or key:release() then return 2 end
    local ctx = env.engine.context
    if not is_prediction_active(ctx) then
        return 2
    end

    local repr = key:repr()
    -- Escape: let C++ predictor handle Escape cleanly (sets last_action_=kDelete & clears)
    if repr == "Escape" then
        return 2
    end

    -- Tab: desktop 1-key accept #1 predicted word
    if repr == "Tab" and ctx:has_menu() then
        ctx:select(0)
        return 1
    end

    -- First-tap pass-through for Return, BackSpace, Space, Punctuation, Arrows
    if PASS_THROUGH_KEYS[repr] then
        if repr == "Return" or repr == "KP_Enter" or repr == "BackSpace" then
            store.last_commit = ""
            store.last_commit_ts = 0
        end
        dismiss_prediction(env)
        return 2 -- kNoop: app/punctuator immediately receives the key on FIRST press!
    end

    -- Typing any new ASCII letter immediately dismisses prediction and starts normal Xiaohe typing
    if #repr == 1 and repr:match("[A-Za-z]") then
        dismiss_prediction(env)
        return 2
    end
    if repr:match("^Shift%+[A-Za-z]$") then
        dismiss_prediction(env)
        return 2
    end

    -- Digits 1-5 select predicted candidate; 6-9 / 0 clear prediction and pass through
    if repr:match("^[67890]$") then
        dismiss_prediction(env)
        return 2
    end

    return 2
end

return processor
