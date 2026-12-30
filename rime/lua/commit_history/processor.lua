-- 上屏历史监听处理器（记录最近 5 条非空上屏记录供 dTh 回溯）
local store = require("commit_history.store")

local processor = {}

function processor.init(env)
    store.load()
    env.hist_conn = env.engine.context.commit_notifier:connect(function(ctx)
        pcall(function()
            local text = ctx:get_commit_text()
            if text and #text >= 2 then
                store.push(text)
            end
        end)
    end)
end

function processor.fini(env)
    if env.hist_conn then
        pcall(function() env.hist_conn:disconnect() end)
        env.hist_conn = nil
    end
end

function processor.func(key, env)
    return 2 -- kNoop
end

return processor
