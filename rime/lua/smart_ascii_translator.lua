-- 智能英文免切换识别：驼峰 / 全大写 / snake_case / 文件名与域名 / 邮箱 / URL / 路径 / CLI 参数自动作为第 1 候选直出英文
-- 严格避开 dT* / odt* / cC* / uU* 特殊前缀，绝不破坏 nihc. -> 你好。、_ -> —— 与 - 翻页
local function is_smart_ascii(s)
    if not s or #s < 2 then return false end
    -- 避开所有工具触发前缀
    if s:match("^dT") or s:match("^odt") or s:match("^cC") or s:match("^uU") or s:match("^R[0-9]") then return false end
    if s:match("^/sym") or s:match("^/em") or s:match("^/=") or s == "/?" or s == "/h" or s == "/help" or s:match("^oem") then return false end
    if s == "/mima" or s == "/mimas" or s == "/uuid7" or s == "/ulid" then return false end
    -- 1. camelCase（至少 2 个小写开头 + 至少 1 个大写，如 commitText / useState / macOS）
    if s:match("^[a-z][a-z]+[A-Z][A-Za-z0-9_]*$") then return true end
    -- 2. PascalCase（至少 2 个大写段，如 AppPrefs / TextKeyboard / GitHub）
    if s:match("^[A-Z][a-z]+[A-Z][A-Za-z0-9_]*$") then return true end
    -- 3. 全大写缩写（2+ 大写字母，如 API / JSON / SQL / HTTP / URL / CPU）
    if s:match("^[A-Z][A-Z]+[A-Za-z0-9_-]*$") then return true end
    -- 4. snake_case（如 user_id / next_word / custom_phrase_double）
    if s:match("^[A-Za-z][A-Za-z0-9]*_[A-Za-z0-9_]+$") then return true end
    -- 5. 带后缀文件名 / 域名 / 版本号（如 main.dart / index.ts / example.com / v1.2.3；不匹配以 . 结尾的字符串）
    if s:match("^[A-Za-z][A-Za-z0-9_-]*%.[A-Za-z0-9][A-Za-z0-9._-]*$") then return true end
    -- 6. Email / URL（如 name@example.com / https://... / www.xxx.com）
    if s:match("^[A-Za-z0-9._%-]+@[A-Za-z0-9.-]+%.[A-Za-z]+$") then return true end
    if s:match("^https?://%S+$") or s:match("^www%.[A-Za-z0-9.-]+$") then return true end
    -- 7. 路径 / CLI 参数（如 ~/projects、/Users/alice、--offline）
    if s:match("^[/~][A-Za-z0-9._/~-]+$") or s:match("^%-%-[a-z][a-z0-9-]*$") then return true end
    return false
end

local function translator(input, seg, env)
    if is_smart_ascii(input) then
        local cand = Candidate("smart_ascii", seg.start, seg._end, input, "英文")
        cand.quality = 99999
        yield(cand)
    end
end

return translator
