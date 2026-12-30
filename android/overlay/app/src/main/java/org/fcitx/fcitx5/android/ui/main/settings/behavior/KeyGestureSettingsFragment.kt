/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * Interactive 26-Key Gesture Reference, Help & Per-Key Customizer.
 */
package org.fcitx.fcitx5.android.ui.main.settings.behavior

import android.os.Bundle
import android.view.Menu
import android.view.MenuInflater
import android.view.MenuItem
import android.view.View
import android.widget.EditText
import android.widget.Toast
import androidx.appcompat.app.AlertDialog
import androidx.core.view.MenuProvider
import androidx.lifecycle.Lifecycle
import androidx.preference.Preference
import org.fcitx.fcitx5.android.R
import org.fcitx.fcitx5.android.data.prefs.AppPrefs
import org.fcitx.fcitx5.android.input.keyboard.KeyGestureConfig
import org.fcitx.fcitx5.android.input.keyboard.SwipeDownHintStyle
import org.fcitx.fcitx5.android.ui.common.PaddingPreferenceFragment
import org.fcitx.fcitx5.android.utils.addCategory
import org.fcitx.fcitx5.android.utils.addPreference
import org.fcitx.fcitx5.android.utils.item

class KeyGestureSettingsFragment : PaddingPreferenceFragment() {

    override fun onViewCreated(view: View, savedInstanceState: Bundle?) {
        super.onViewCreated(view, savedInstanceState)
        requireActivity().addMenuProvider(object : MenuProvider {
            override fun onCreateMenu(menu: Menu, menuInflater: MenuInflater) {
                menu.item("恢复全部默认") {
                    AlertDialog.Builder(requireContext())
                        .setTitle("恢复 26 键默认映射？")
                        .setMessage("所有自定义的上滑与下滑键位都将重置为默认推荐预设。")
                        .setPositiveButton("恢复默认") { _, _ ->
                            KeyGestureConfig.resetAll()
                            rebuildPreferences()
                            Toast.makeText(requireContext(), "已恢复默认 26 键手势映射", Toast.LENGTH_SHORT).show()
                        }
                        .setNegativeButton(android.R.string.cancel, null)
                        .show()
                }
            }

            override fun onMenuItemSelected(menuItem: MenuItem): Boolean = false
        }, viewLifecycleOwner, Lifecycle.State.STARTED)
    }

    override fun onCreatePreferences(savedInstanceState: Bundle?, rootKey: String?) {
        rebuildPreferences()
    }

    private fun rebuildPreferences() {
        val ctx = requireContext()
        val stylePref = AppPrefs.getInstance().keyboard.swipeDownHintStyle
        val curStyle = stylePref.getValue()
        val curStyleTitle = getString(curStyle.stringRes)
        val curThreshold = AppPrefs.getInstance().keyboard.gestureSwipeThresholdDp.getValue()

        preferenceScreen = preferenceManager.createPreferenceScreen(ctx).apply {
            addCategory("手势与底排操作说明") {
                addPreference(
                    title = "📖 键帽布局与快捷操作速查（右上 · 左下）",
                    summary = "↗ 键帽右上角标 = 手指上滑触发（数字/标点）\n" +
                        "↙ 键帽左下角图标 = 手指下滑触发（气泡实时预览，拖回中间取消）\n" +
                        "• 蓝底 Enter 键（右上角麦克风标）：上滑直接离线语音，长按选语音/单手/数字行\n" +
                        "• 删除键 Backspace：上滑一键清空（带撤销），左滑连续删词\n" +
                        "• 空格键：左右滑移动光标，长按切换输入法",
                    icon = R.drawable.ic_baseline_info_24
                ) {
                    showFullMappingSheet()
                }
                addPreference(
                    title = "键帽左下角（下滑）标注样式",
                    summary = "当前：$curStyleTitle（点此切换矢量图标 / 短词 / 隐藏）",
                    icon = R.drawable.ic_baseline_palette_24
                ) {
                    showHintStylePicker()
                }
                addPreference(
                    title = "上下滑触发灵敏度（滑动距离）",
                    summary = "当前：${curThreshold}dp（值越小越灵敏，值越大越防误触，实时生效）",
                    icon = R.drawable.ic_cursor_move
                ) {
                    showSensitivityPicker()
                }
                addPreference(
                    title = "一键切换手势方案预设",
                    summary = "快速在「左手全能 52 槽 / 左手精简流 / 经典双手 / 极净单层」之间切换",
                    icon = R.drawable.ic_baseline_keyboard_24
                ) {
                    showPresetPicker()
                }
            }

            val rowHeaders = listOf(
                "第一排 Q–P（左手默认：↑ 数字 1–0 ｜ ↓ 中英 / AI三联 / 跨端历史 / 工具）",
                "第二排 A–L（左手默认：↑ @ / () - 、 * + = # ｜ ↓ 全选 / 表情 / 传图拉云 / 光标）",
                "第三排 Z–M（左手默认：↑ ' : \"\" ? ! _ % ｜ ↓ 撤销剪切复制粘贴 / 剪板密码）"
            )
            KeyGestureConfig.QWERTY_ROWS.forEachIndexed { idx, row ->
                addCategory(rowHeaders[idx]) {
                    row.forEach { letter ->
                        val up = KeyGestureConfig.getUp(letter)
                        val down = KeyGestureConfig.getDown(letter)
                        val customizedMark = if (KeyGestureConfig.hasCustomOverride(letter)) " ★" else ""
                        val upShort = up.keycapLabel().ifEmpty { "空" }
                        val downShort = down.keycapLabel().ifEmpty { "空" }
                        val iconRes = down.iconRes().takeIf { it != 0 } ?: R.drawable.ic_baseline_keyboard_24
                        addPreference(
                            title = "$letter$customizedMark   ↑ $upShort   ｜   ↓ $downShort",
                            summary = "上滑：${up.summaryLabel()}  ·  下滑：${down.summaryLabel()}",
                            icon = iconRes
                        ) {
                            showKeyEditMenu(letter)
                        }
                    }
                }
            }
        }
    }

    private fun showFullMappingSheet() {
        val ctx = requireContext()
        AlertDialog.Builder(ctx)
            .setTitle("26 键手势映射总览")
            .setMessage(KeyGestureConfig.buildLiveHelpSummary())
            .setPositiveButton(android.R.string.ok, null)
            .show()
    }

    private fun showHintStylePicker() {
        val ctx = requireContext()
        val entries = SwipeDownHintStyle.entries
        val labels = entries.map { getString(it.stringRes) }.toTypedArray()
        val cur = entries.indexOf(AppPrefs.getInstance().keyboard.swipeDownHintStyle.getValue()).coerceAtLeast(0)
        AlertDialog.Builder(ctx)
            .setTitle("键帽底部（下滑）标注样式")
            .setSingleChoiceItems(labels, cur) { dialog, which ->
                AppPrefs.getInstance().keyboard.swipeDownHintStyle.setValue(entries[which])
                dialog.dismiss()
                rebuildPreferences()
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun showSensitivityPicker() {
        val ctx = requireContext()
        val options = listOf(
            24 to "24dp — 极速灵敏（轻划即触发）",
            28 to "28dp — 轻快灵敏",
            34 to "34dp — 均衡推荐（默认）",
            42 to "42dp — 稳重偏防误触",
            50 to "50dp — 强防误触（需明显长划）"
        )
        val curVal = AppPrefs.getInstance().keyboard.gestureSwipeThresholdDp.getValue()
        val curIdx = options.indexOfFirst { it.first == curVal }.let { if (it >= 0) it else 2 }
        AlertDialog.Builder(ctx)
            .setTitle("上下滑触发灵敏度")
            .setSingleChoiceItems(options.map { it.second }.toTypedArray(), curIdx) { dialog, which ->
                val chosen = options[which].first
                AppPrefs.getInstance().keyboard.gestureSwipeThresholdDp.setValue(chosen)
                dialog.dismiss()
                rebuildPreferences()
                Toast.makeText(ctx, "上下滑灵敏度已调整为 ${chosen}dp", Toast.LENGTH_SHORT).show()
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun showPresetPicker() {
        val ctx = requireContext()
        val presets = KeyGestureConfig.GesturePreset.entries
        val labels = presets.map { "${it.title}\n${it.summary}" }.toTypedArray()
        AlertDialog.Builder(ctx)
            .setTitle("选择手势方案预设")
            .setItems(labels) { _, which ->
                val chosen = presets[which]
                KeyGestureConfig.applyPreset(chosen)
                rebuildPreferences()
                Toast.makeText(ctx, "已切换为「${chosen.title}」", Toast.LENGTH_SHORT).show()
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun showKeyEditMenu(letter: String) {
        val ctx = requireContext()
        val up = KeyGestureConfig.getUp(letter)
        val down = KeyGestureConfig.getDown(letter)
        val items = arrayOf(
            "编辑 ↗ 上滑（右上角标，当前：${up.summaryLabel()}）",
            "编辑 ↙ 下滑（左下图标，当前：${down.summaryLabel()}）",
            "恢复 $letter 键为默认配置"
        )
        AlertDialog.Builder(ctx)
            .setTitle("自定义「$letter」键手势")
            .setItems(items) { _, which ->
                when (which) {
                    0 -> showBindingPicker(letter, isDown = false)
                    1 -> showBindingPicker(letter, isDown = true)
                    2 -> {
                        KeyGestureConfig.resetKey(letter)
                        rebuildPreferences()
                        Toast.makeText(ctx, "已恢复 $letter 键默认配置", Toast.LENGTH_SHORT).show()
                    }
                }
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun showBindingPicker(letter: String, isDown: Boolean) {
        val ctx = requireContext()
        val dirTitle = if (isDown) "↓ 下滑" else "↑ 上滑"
        val builtins = KeyGestureConfig.BuiltinAction.entries
        val labels = mutableListOf<String>()
        labels.add("✏️ 输入自定义符号或文本…")
        labels.add("🚫 不绑定（留空）")
        builtins.forEach { a ->
            labels.add("[${a.category}] ${a.shortLabel} — ${a.displayName}")
        }
        AlertDialog.Builder(ctx)
            .setTitle("设置 $letter 键 $dirTitle 功能")
            .setItems(labels.toTypedArray()) { _, which ->
                when (which) {
                    0 -> showCustomTextDialog(letter, isDown)
                    1 -> {
                        KeyGestureConfig.setBinding(letter, isDown, KeyGestureConfig.Binding.None)
                        rebuildPreferences()
                    }
                    else -> {
                        val action = builtins[which - 2]
                        KeyGestureConfig.setBinding(letter, isDown, KeyGestureConfig.Binding.Action(action))
                        rebuildPreferences()
                    }
                }
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }

    private fun showCustomTextDialog(letter: String, isDown: Boolean) {
        val ctx = requireContext()
        val dirTitle = if (isDown) "↓ 下滑" else "↑ 上滑"
        val cur = (if (isDown) KeyGestureConfig.getDown(letter) else KeyGestureConfig.getUp(letter))
        val edit = EditText(ctx).apply {
            hint = "如 @ 、 _ % () 「」 或常用短语"
            if (cur is KeyGestureConfig.Binding.Symbol) {
                setText(cur.text)
                setSelection(cur.text.length)
            }
        }
        AlertDialog.Builder(ctx)
            .setTitle("自定义 $letter 键 $dirTitle 文本/符号")
            .setView(edit)
            .setPositiveButton(android.R.string.ok) { _, _ ->
                val txt = edit.text.toString()
                if (txt.isEmpty()) {
                    KeyGestureConfig.setBinding(letter, isDown, KeyGestureConfig.Binding.None)
                } else {
                    KeyGestureConfig.setBinding(letter, isDown, KeyGestureConfig.Binding.Symbol(txt))
                }
                rebuildPreferences()
            }
            .setNegativeButton(android.R.string.cancel, null)
            .show()
    }
}
