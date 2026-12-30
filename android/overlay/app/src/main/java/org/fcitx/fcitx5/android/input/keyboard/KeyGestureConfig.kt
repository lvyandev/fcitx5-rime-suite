/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * Configurable 26-Key Dual-Layer Gesture Engine (Swipe Up on Top + Swipe Down on Bottom).
 */
package org.fcitx.fcitx5.android.input.keyboard

import androidx.annotation.DrawableRes
import org.fcitx.fcitx5.android.R
import org.fcitx.fcitx5.android.data.prefs.AppPrefs
import org.json.JSONObject

object KeyGestureConfig {

    val QWERTY_ROWS: List<List<String>> = listOf(
        listOf("Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P"),
        listOf("A", "S", "D", "F", "G", "H", "J", "K", "L"),
        listOf("Z", "X", "C", "V", "B", "N", "M")
    )

    val ALL_KEYS: List<String> = QWERTY_ROWS.flatten()

    enum class BuiltinAction(
        val id: String,
        val shortLabel: String,
        val displayName: String,
        val category: String,
        @DrawableRes val iconRes: Int,
        val description: String
    ) {
        // 文本编辑
        EDIT_SELECT_ALL("edit_select_all", "全选", "全选", "文本编辑", R.drawable.ic_gesture_select_all_24, "选中当前输入框全部内容"),
        EDIT_UNDO("edit_undo", "撤销", "撤销", "文本编辑", R.drawable.ic_baseline_undo_24, "撤销上一步输入或删除"),
        EDIT_REDO("edit_redo", "重做", "重做", "文本编辑", R.drawable.ic_baseline_redo_24, "恢复刚才撤销的操作"),
        EDIT_CUT("edit_cut", "剪切", "剪切", "文本编辑", R.drawable.ic_baseline_content_cut_24, "剪切选中文本"),
        EDIT_COPY("edit_copy", "复制", "复制", "文本编辑", R.drawable.ic_baseline_content_copy_24, "复制选中文本"),
        EDIT_PASTE("edit_paste", "粘贴", "粘贴", "文本编辑", R.drawable.ic_gesture_paste_24, "粘贴系统剪贴板文本"),
        CLEAR_INPUT("clear_input", "清空", "清空输入框", "文本编辑", R.drawable.ic_baseline_delete_sweep_24, "一键清空输入框（带撤销）"),

        // 光标与键盘控制
        TOGGLE_LANG("toggle_lang", "中英", "切换中/英文", "键盘与光标", R.drawable.ic_baseline_language_24, "一键切换中文小鹤双拼与英文模式"),
        CURSOR_HOME("cursor_home", "行首", "光标移到开头", "键盘与光标", R.drawable.ic_baseline_first_page_24, "光标瞬间跳至输入框最前面"),
        CURSOR_END("cursor_end", "行尾", "光标移到末尾", "键盘与光标", R.drawable.ic_baseline_last_page_24, "光标瞬间跳至输入框最末尾"),
        OPEN_EDITING("open_editing", "编辑", "精准编辑面板", "键盘与光标", R.drawable.ic_cursor_move, "打开方向键与选区精准编辑面板"),
        TOGGLE_ONE_HANDED("toggle_one_handed", "单手", "单手模式", "键盘与光标", R.drawable.ic_gesture_one_handed_24, "切换正常模式与单手模式"),
        TOGGLE_NUM_ROW("toggle_num_row", "数行", "顶部数字行", "键盘与光标", R.drawable.ic_gesture_num123_24, "显/隐键盘顶部独立数字行"),
        VOICE_INPUT("voice_input", "语音", "离线语音输入", "键盘与光标", R.drawable.ic_baseline_keyboard_voice_24, "启动离线语音转写"),
        UPPERCASE_SELF("uppercase_self", "大写", "输出当前大写字母", "键盘与光标", R.drawable.ic_capslock_once, "直接输出该键的大写字母"),

        // AI 助手
        AI_QUICK_ASK("ai_quick_ask", "随手查", "随手查（大脑/联网/命令/记待办）", "AI 助手", R.drawable.ic_baseline_search_24, "弹出悬浮框正常按空格打字：查 知识中枢、联网搜索、生成命令或记待办"),
        AI_TRANSLATE("ai_translate", "翻译", "AI 中英互译", "AI 助手", R.drawable.ic_baseline_translate_24, "先纠错再一键翻译当前输入或选中文本"),
        AI_POLISH("ai_polish", "纠错", "AI 智能纠错与润色", "AI 助手", R.drawable.ic_gesture_polish_24, "自动识别同音错别字/语病并润色，标注修改项与歧义提醒"),
        AI_POLITE("ai_polite", "委婉", "AI 委婉回复", "AI 助手", R.drawable.ic_gesture_polite_24, "先纠错再高情商委婉改写当前输入或选中文本"),
        AI_REPORT("ai_report", "改汇报", "AI 改写为工作汇报", "AI 助手", R.drawable.ic_gesture_report_24, "先纠错再将零散内容改写为结论先行的工作汇报"),

        // 跨端云剪贴板
        CLOUD_UPLOAD_IMG("cloud_upload_img", "传图", "传手机最新截图→Mac", "跨端云剪贴板", R.drawable.ic_gesture_upload_img_24, "将相册最新图片秒传到双 Mac 剪贴板"),
        CLOUD_PULL("cloud_pull", "拉云", "立即同步 Mac 剪贴板", "跨端云剪贴板", R.drawable.ic_gesture_cloud_down_24, "强制拉取最新 Mac 文本/图片并弹窗"),
        CLOUD_HISTORY("cloud_history", "跨端", "跨端云剪贴板历史", "跨端云剪贴板", R.drawable.ic_gesture_history_24, "浏览最近 15 条三端图文历史并粘贴"),
        OPEN_CLIPBOARD("open_clipboard", "剪板", "本地剪贴板面板", "跨端云剪贴板", R.drawable.ic_gesture_clip_list_24, "打开 Fcitx5 本地剪贴板历史网格"),

        // Rime 超级工具与符号
        RIME_EMOJI("rime_emoji", "表情", "搜 Emoji (/em/)", "Rime 快捷工具", R.drawable.ic_baseline_tag_faces_24, "触发 /em/ 用拼音快搜 Emoji"),
        RIME_SYM("rime_sym", "符号", "搜超级符号 (/sym/)", "Rime 快捷工具", R.drawable.ic_gesture_symbols_24, "触发 /sym/ 搜索箭头/数学/单位等符号"),
        RIME_CALC("rime_calc", "计算", "即时计算器 (/=)", "Rime 快捷工具", R.drawable.ic_gesture_calc_24, "触发 /= 输入算式实时出结果"),
        RIME_DT("rime_dt", "日期", "日期/时间戳 (dT)", "Rime 快捷工具", R.drawable.ic_gesture_calendar_24, "触发 dT 开发者日期/时间戳/UUID"),
        RIME_STATS("rime_stats", "战报", "近期打字统计", "Rime 快捷工具", R.drawable.ic_gesture_report_24, "一键弹出今日/本月/历史打字字数与语速统计"),
        RIME_CMDS("rime_cmds", "命令", "快捷命令面板 (/)", "Rime 快捷工具", R.drawable.ic_baseline_lightbulb_24, "输入 / 弹出全部快捷命令提示"),
        RIME_PASSWORD("rime_password", "密码", "随机密码 (/mima)", "Rime 快捷工具", R.drawable.ic_gesture_key_24, "触发 /mima 一键生成安全随机密码"),
        RIME_RMB("rime_rmb", "大写", "人民币大写 (R)", "Rime 快捷工具", R.drawable.ic_gesture_yuan_24, "触发 R 将数字转为中文大写金额"),
        RIME_HOLIDAY("rime_holiday", "节日", "节假日倒计时 (djr)", "Rime 快捷工具", R.drawable.ic_gesture_holiday_24, "触发 djr 查看近期节假日倒计时"),
        OPEN_EMOJI_PICKER("open_emoji_picker", "颜表", "Emoji 选择器面板", "Rime 快捷工具", R.drawable.ic_baseline_emoji_people_24, "打开系统 Emoji 分类选择面板"),
        OPEN_SYMBOL_PICKER("open_symbol_picker", "全符", "完整符号面板", "Rime 快捷工具", R.drawable.symbol_other, "打开完整符号分类面板"),
        QUICK_PHRASE("quick_phrase", "短语", "快捷短语", "Rime 快捷工具", R.drawable.ic_baseline_format_quote_24, "触发 Fcitx5 QuickPhrase 快捷短语"),
        PAIR_PAREN("pair_paren", "()", "成对括号 ()/（）", "Rime 快捷工具", R.drawable.symbol_bracket, "自动上屏成对括号并将光标居中"),
        PAIR_QUOTE("pair_quote", "\"\"", "成对引号 \"\"/“”", "Rime 快捷工具", R.drawable.ic_baseline_format_quote_24, "自动上屏成对引号并将光标居中"),
        SMART_DUNHAO("smart_dunhao", "、", "顿号 、（英文态 ;）", "Rime 快捷工具", R.drawable.symbol_fullwidth, "中文模式输入「、」，英文模式输入「;」"),
        SHOW_HELP("show_help", "帮助", "手势映射与帮助", "键盘与光标", R.drawable.ic_baseline_info_24, "弹出 26 键手势总览与设置入口");

        companion object {
            private val byId = entries.associateBy { it.id }
            fun fromId(id: String): BuiltinAction? = byId[id]
        }
    }

    sealed class Binding {
        data object None : Binding()
        data class Action(val action: BuiltinAction) : Binding()
        data class Symbol(val text: String) : Binding()

        fun encode(): String = when (this) {
            None -> "none"
            is Action -> "action:${action.id}"
            is Symbol -> "text:$text"
        }

        fun keycapLabel(): String = when (this) {
            None -> ""
            is Action -> action.shortLabel
            is Symbol -> text
        }

        fun previewLabel(): String = when (this) {
            None -> ""
            is Action -> action.shortLabel
            is Symbol -> text
        }

        fun summaryLabel(): String = when (this) {
            None -> "未绑定"
            is Action -> "${action.shortLabel}（${action.displayName}）"
            is Symbol -> "符号「$text」"
        }

        @DrawableRes
        fun iconRes(): Int = when (this) {
            None -> 0
            is Action -> action.iconRes
            is Symbol -> R.drawable.ic_baseline_edit_24
        }

        companion object {
            fun decode(raw: String?): Binding? {
                if (raw.isNullOrEmpty()) return null
                return when {
                    raw == "none" -> None
                    raw.startsWith("action:") -> {
                        val a = BuiltinAction.fromId(raw.removePrefix("action:")) ?: return null
                        Action(a)
                    }
                    raw.startsWith("text:") -> {
                        val t = raw.removePrefix("text:")
                        if (t.isEmpty()) None else Symbol(t)
                    }
                    else -> Symbol(raw)
                }
            }
        }
    }

    val DEFAULT_UP: Map<String, Binding> = mapOf(
        // Row 1: Digits 1..0
        "Q" to Binding.Symbol("1"),
        "W" to Binding.Symbol("2"),
        "E" to Binding.Symbol("3"),
        "R" to Binding.Symbol("4"),
        "T" to Binding.Symbol("5"),
        "Y" to Binding.Symbol("6"),
        "U" to Binding.Symbol("7"),
        "I" to Binding.Symbol("8"),
        "O" to Binding.Symbol("9"),
        "P" to Binding.Symbol("0"),
        // Row 2 (Left-Hand Ergonomic): @ / () - 、 in left-thumb golden zone; * + = # on right
        "A" to Binding.Symbol("@"),
        "S" to Binding.Symbol("/"),
        "D" to Binding.Action(BuiltinAction.PAIR_PAREN),
        "F" to Binding.Symbol("-"),
        "G" to Binding.Action(BuiltinAction.SMART_DUNHAO),
        "H" to Binding.Symbol("*"),
        "J" to Binding.Symbol("+"),
        "K" to Binding.Symbol("="),
        "L" to Binding.Symbol("#"),
        // Row 3: High-frequency symbols + auto-pair "" + _ & %
        "Z" to Binding.Symbol("'"),
        "X" to Binding.Symbol(":"),
        "C" to Binding.Action(BuiltinAction.PAIR_QUOTE),
        "V" to Binding.Symbol("?"),
        "B" to Binding.Symbol("!"),
        "N" to Binding.Symbol("_"),
        "M" to Binding.Symbol("%")
    )

    val DEFAULT_DOWN: Map<String, Binding> = mapOf(
        // Row 1 (Left-Hand Ergonomic): Lang + AI suite + Cloud History in left-thumb zone; low-freq tools on right
        "Q" to Binding.Action(BuiltinAction.TOGGLE_LANG),
        "W" to Binding.Action(BuiltinAction.AI_QUICK_ASK),
        "E" to Binding.Action(BuiltinAction.AI_POLISH),
        "R" to Binding.Action(BuiltinAction.AI_TRANSLATE),
        "T" to Binding.Action(BuiltinAction.CLOUD_HISTORY),
        "Y" to Binding.Action(BuiltinAction.EDIT_REDO),
        "U" to Binding.Action(BuiltinAction.AI_POLITE),
        "I" to Binding.Action(BuiltinAction.RIME_STATS),
        "O" to Binding.Action(BuiltinAction.RIME_SYM),
        "P" to Binding.Action(BuiltinAction.RIME_CALC),
        // Row 2 (Left-Hand Ergonomic): Select All + Emoji + Cloud Upload/Pull + Date on left; Cursor/Edit/OneHand on right
        "A" to Binding.Action(BuiltinAction.EDIT_SELECT_ALL),
        "S" to Binding.Action(BuiltinAction.RIME_EMOJI),
        "D" to Binding.Action(BuiltinAction.CLOUD_UPLOAD_IMG),
        "F" to Binding.Action(BuiltinAction.CLOUD_PULL),
        "G" to Binding.Action(BuiltinAction.RIME_DT),
        "H" to Binding.Action(BuiltinAction.CURSOR_HOME),
        "J" to Binding.Action(BuiltinAction.OPEN_EDITING),
        "K" to Binding.Action(BuiltinAction.TOGGLE_ONE_HANDED),
        "L" to Binding.Action(BuiltinAction.CURSOR_END),
        // Row 3: Desktop Edit 4-pack + Local Clipboard + NumberRow + Password
        "Z" to Binding.Action(BuiltinAction.EDIT_UNDO),
        "X" to Binding.Action(BuiltinAction.EDIT_CUT),
        "C" to Binding.Action(BuiltinAction.EDIT_COPY),
        "V" to Binding.Action(BuiltinAction.EDIT_PASTE),
        "B" to Binding.Action(BuiltinAction.OPEN_CLIPBOARD),
        "N" to Binding.Action(BuiltinAction.TOGGLE_NUM_ROW),
        "M" to Binding.Action(BuiltinAction.RIME_PASSWORD)
    )

    private val CLASSIC_UP: Map<String, Binding> = mapOf(
        "S" to Binding.Symbol("*"),
        "D" to Binding.Symbol("+"),
        "G" to Binding.Symbol("="),
        "H" to Binding.Symbol("/"),
        "J" to Binding.Symbol("#"),
        "K" to Binding.Action(BuiltinAction.PAIR_PAREN),
        "L" to Binding.Action(BuiltinAction.SMART_DUNHAO)
    )

    private val CLASSIC_DOWN: Map<String, Binding> = mapOf(
        "W" to Binding.Action(BuiltinAction.AI_POLITE),
        "E" to Binding.Action(BuiltinAction.RIME_EMOJI),
        "R" to Binding.Action(BuiltinAction.RIME_STATS),
        "T" to Binding.Action(BuiltinAction.AI_TRANSLATE),
        "U" to Binding.Action(BuiltinAction.CLOUD_UPLOAD_IMG),
        "I" to Binding.Action(BuiltinAction.CLOUD_PULL),
        "O" to Binding.Action(BuiltinAction.AI_QUICK_ASK),
        "P" to Binding.Action(BuiltinAction.AI_POLISH),
        "S" to Binding.Action(BuiltinAction.RIME_SYM),
        "D" to Binding.Action(BuiltinAction.RIME_DT),
        "F" to Binding.Action(BuiltinAction.TOGGLE_ONE_HANDED),
        "G" to Binding.Action(BuiltinAction.RIME_CALC),
        "K" to Binding.Action(BuiltinAction.CLOUD_HISTORY)
    )

    @Volatile
    private var cachedRaw: String? = null
    @Volatile
    private var cachedOverrides: Map<String, Pair<Binding?, Binding?>> = emptyMap()

    private fun loadOverrides(): Map<String, Pair<Binding?, Binding?>> {
        val raw = runCatching { AppPrefs.getInstance().internal.customKeyGestures.getValue() }.getOrDefault("{}")
        if (raw == cachedRaw) return cachedOverrides
        val map = mutableMapOf<String, Pair<Binding?, Binding?>>()
        runCatching {
            val root = JSONObject(raw.ifBlank { "{}" })
            val keys = root.keys()
            while (keys.hasNext()) {
                val k = keys.next().uppercase()
                val obj = root.optJSONObject(k) ?: continue
                val up = if (obj.has("up")) Binding.decode(obj.optString("up")) else null
                val down = if (obj.has("down")) Binding.decode(obj.optString("down")) else null
                map[k] = up to down
            }
        }
        cachedRaw = raw
        cachedOverrides = map
        return map
    }

    fun getUp(letter: String): Binding {
        val k = letter.uppercase()
        return loadOverrides()[k]?.first ?: DEFAULT_UP[k] ?: Binding.None
    }

    fun getDown(letter: String): Binding {
        val k = letter.uppercase()
        return loadOverrides()[k]?.second ?: DEFAULT_DOWN[k] ?: Binding.None
    }

    fun setBinding(letter: String, isDown: Boolean, binding: Binding?) {
        val k = letter.uppercase()
        val raw = runCatching { AppPrefs.getInstance().internal.customKeyGestures.getValue() }.getOrDefault("{}")
        val root = runCatching { JSONObject(raw.ifBlank { "{}" }) }.getOrElse { JSONObject() }
        val obj = root.optJSONObject(k) ?: JSONObject()
        val field = if (isDown) "down" else "up"
        if (binding == null) {
            obj.remove(field)
        } else {
            obj.put(field, binding.encode())
        }
        if (obj.length() == 0) {
            root.remove(k)
        } else {
            root.put(k, obj)
        }
        cachedRaw = null
        AppPrefs.getInstance().internal.customKeyGestures.setValue(root.toString())
    }

    fun resetKey(letter: String) {
        val k = letter.uppercase()
        val raw = runCatching { AppPrefs.getInstance().internal.customKeyGestures.getValue() }.getOrDefault("{}")
        val root = runCatching { JSONObject(raw.ifBlank { "{}" }) }.getOrElse { JSONObject() }
        root.remove(k)
        cachedRaw = null
        AppPrefs.getInstance().internal.customKeyGestures.setValue(root.toString())
    }

    fun resetAll() {
        cachedRaw = null
        AppPrefs.getInstance().internal.customKeyGestures.setValue("{}")
    }

    enum class GesturePreset(val title: String, val summary: String) {
        FULL_DEFAULT("左手全能 52 槽（默认推荐）", "全部 26 键上下滑均绑定；高频标点(/ () 、)、AI(W/E/R) 与跨端同步(T/D/F) 全部落位左手黄金区"),
        MINIMAL_FLOW("左手精简流（12 个核心下滑）", "保留 26 键上滑；下滑仅留左手高频：中英(Q)、随手查/纠错/翻译/跨端历史(W/E/R/T)、传图/拉云(D/F)、编辑五件套(A/Z/X/C/V)"),
        CLASSIC_BALANCED("经典双手预设（原 v15 布局）", "恢复早期双手分布（S=*、H=/、K=()、L=、、O=随手查、P=纠错）"),
        SYMBOLS_ONLY("极净单层（仅保留上滑）", "保留全部 26 键上滑数字/标点，清空所有下滑槽位防误触")
    }

    fun applyPreset(preset: GesturePreset) {
        when (preset) {
            GesturePreset.FULL_DEFAULT -> resetAll()
            GesturePreset.MINIMAL_FLOW -> {
                val keepDown = setOf("Q", "W", "E", "R", "T", "A", "D", "F", "Z", "X", "C", "V")
                val root = JSONObject()
                ALL_KEYS.forEach { k ->
                    if (k !in keepDown) {
                        root.put(k, JSONObject().put("down", Binding.None.encode()))
                    }
                }
                cachedRaw = null
                AppPrefs.getInstance().internal.customKeyGestures.setValue(root.toString())
            }
            GesturePreset.CLASSIC_BALANCED -> {
                val root = JSONObject()
                ALL_KEYS.forEach { k ->
                    val obj = JSONObject()
                    CLASSIC_UP[k]?.let { obj.put("up", it.encode()) }
                    CLASSIC_DOWN[k]?.let { obj.put("down", it.encode()) }
                    if (obj.length() > 0) root.put(k, obj)
                }
                cachedRaw = null
                AppPrefs.getInstance().internal.customKeyGestures.setValue(root.toString())
            }
            GesturePreset.SYMBOLS_ONLY -> {
                val root = JSONObject()
                ALL_KEYS.forEach { k ->
                    root.put(k, JSONObject().put("down", Binding.None.encode()))
                }
                cachedRaw = null
                AppPrefs.getInstance().internal.customKeyGestures.setValue(root.toString())
            }
        }
    }

    fun hasCustomOverride(letter: String): Boolean {
        val k = letter.uppercase()
        return loadOverrides().containsKey(k)
    }

    fun toKeyAction(binding: Binding, keyLetter: String, isChineseMode: Boolean): KeyAction? = when (binding) {
        Binding.None -> null
        is Binding.Symbol -> {
            if (binding.text.length == 1) {
                KeyAction.FcitxKeyAction(binding.text)
            } else {
                KeyAction.CommitAction(binding.text)
            }
        }
        is Binding.Action -> when (binding.action) {
            BuiltinAction.PAIR_PAREN -> KeyAction.FcitxKeyAction("(")
            BuiltinAction.PAIR_QUOTE -> KeyAction.FcitxKeyAction("\"")
            BuiltinAction.SMART_DUNHAO -> {
                if (isChineseMode) KeyAction.CommitAction("、")
                else KeyAction.FcitxKeyAction(";")
            }
            BuiltinAction.UPPERCASE_SELF -> KeyAction.CommitAction(keyLetter.uppercase())
            BuiltinAction.TOGGLE_LANG -> KeyAction.GestureShortcutAction(binding.action.id)
            BuiltinAction.TOGGLE_ONE_HANDED -> KeyAction.ToggleOneHandedModeAction
            BuiltinAction.TOGGLE_NUM_ROW -> KeyAction.ToggleNumberRowAction
            BuiltinAction.CLEAR_INPUT -> KeyAction.ClearInputAction
            BuiltinAction.VOICE_INPUT -> KeyAction.VoiceInputAction
            BuiltinAction.QUICK_PHRASE -> KeyAction.QuickPhraseAction
            else -> KeyAction.GestureShortcutAction(binding.action.id)
        }
    }

    fun buildLiveHelpSummary(): String {
        val sb = StringBuilder()
        sb.appendLine("【手势规则（右上上滑 · 左下下滑）】")
        sb.appendLine("• 键帽右上角标 → 手指上滑触发（数字/标点）")
        sb.appendLine("• 键帽左下角图标 → 手指下滑触发（气泡实时预览，拖回中间取消）")
        sb.appendLine("• 蓝底 Enter 键 → 上滑/长按启动离线语音（右上角麦克风图标）")
        sb.appendLine("• 删除键 Backspace → 上滑一键清空（带撤销），左滑连续删词")
        sb.appendLine("• 空格键 → 左右滑移动光标，长按切换输入法")
        sb.appendLine()
        val rowNames = listOf("第一排 Q–P", "第二排 A–L", "第三排 Z–M")
        QWERTY_ROWS.forEachIndexed { idx, row ->
            sb.appendLine("【${rowNames[idx]}】")
            row.forEach { k ->
                val up = getUp(k)
                val down = getDown(k)
                val upStr = up.keycapLabel().ifEmpty { "—" }
                val downStr = when (down) {
                    Binding.None -> "—"
                    is Binding.Action -> "${down.action.shortLabel}(${down.action.displayName})"
                    is Binding.Symbol -> down.text
                }
                sb.appendLine("  $k   ↑ $upStr   ｜   ↓ $downStr")
            }
            sb.appendLine()
        }
        sb.appendLine("【Rime 快捷命令速查】")
        sb.appendLine("  /       全部命令面板    /=     即时计算器")
        sb.appendLine("  /em/    拼音搜 Emoji    /sym/  搜超级符号")
        sb.appendLine("  dT      日期/时间戳     /mima  随机强密码")
        sb.appendLine("  R123    人民币大写      djr    节假日倒计时")
        return sb.toString().trimEnd()
    }
}
