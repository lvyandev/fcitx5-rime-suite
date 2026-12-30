-- 手动一键置顶 / 取消置顶候选词（快捷键 Ctrl+P）
local store = require("super_pin.store")

local processor = {}

function processor.init(env)
    store.load()
    local ok, k = pcall(function()
        return env.engine.schema.config:get_string("key_binder/pin_cand")
    end)
    env.pin_key = (ok and k and #k > 0) and k or "Control+p"
end

function processor.func(key, env)
    if key:release() then return 2 end
    local ctx = env.engine.context
    if not ctx:has_menu() then return 2 end
    if key:repr() ~= env.pin_key then return 2 end
    local cand = ctx:get_selected_candidate()
    if not cand or not cand.text then return 2 end
    local code = (ctx.input or ""):gsub("%s+", "")
    if #code == 0 then return 2 end

    store.toggle(code, cand.text)
    ctx:refresh_non_confirmed_composition()
    return 1 -- kAccept
end

return processor
