-- 趣味打字战报统计处理器（监听 commit_notifier 实时累计字数与均速）
local store = require("typing_stats.store")

local processor = {}

function processor.init(env)
    store.load()
    env.stats_conn = env.engine.context.commit_notifier:connect(function(ctx)
        pcall(function()
            local text = ctx:get_commit_text()
            if text and #text > 0 then
                store.record_commit(text)
            end
        end)
    end)
end

function processor.fini(env)
    if store.state.dirty > 0 then
        store.save()
    end
    if env.stats_conn then
        pcall(function() env.stats_conn:disconnect() end)
        env.stats_conn = nil
    end
end

function processor.func(key, env)
    return 2 -- kNoop
end

return processor
