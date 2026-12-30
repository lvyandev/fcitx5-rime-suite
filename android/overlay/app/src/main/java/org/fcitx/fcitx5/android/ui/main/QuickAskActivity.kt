/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * Floating Quick Ask Dialog Activity (full native Xiaohe + Spacebar + Voice input).
 * Launches above the current app, queries Dev-Brain / Magpie Web Search / Command Gen / Notes,
 * and hands back text cleanly to FcitxInputMethodService when the user taps "上屏".
 */
package org.fcitx.fcitx5.android.ui.main

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import org.fcitx.fcitx5.android.data.ai.QuickAskBridge
import org.fcitx.fcitx5.android.data.ai.QuickAskEngine
import org.fcitx.fcitx5.android.data.ai.QuickAskEngine.AskDomain
import org.fcitx.fcitx5.android.data.ai.QuickAskEngine.AskMode
import org.fcitx.fcitx5.android.utils.clipboardManager
import org.fcitx.fcitx5.android.utils.inputMethodManager

class QuickAskActivity : Activity() {

    private val scope: CoroutineScope = MainScope()
    private var askJob: Job? = null

    private var selectedMode: AskMode = AskMode.Auto
    private var selectedDomain: AskDomain = AskDomain.Personal
    private var currentAnswer: String = ""
    private var currentHasInternalIp: Boolean = false

    private val modeButtons = mutableMapOf<AskMode, TextView>()
    private lateinit var domainChip: TextView
    private lateinit var editText: EditText
    private lateinit var sendButton: TextView
    private lateinit var resultContainer: LinearLayout
    private lateinit var badgeView: TextView
    private lateinit var answerView: TextView
    private lateinit var primaryActionBtn: TextView
    private lateinit var secondaryActionBtn: TextView

    private val isDark: Boolean
        get() = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES

    private fun dp(v: Float): Int = (v * resources.displayMetrics.density + 0.5f).toInt()

    private fun pillBg(fill: Int, stroke: Int = Color.TRANSPARENT, radiusDp: Float = 10f): GradientDrawable =
        GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dp(radiusDp).toFloat()
            setColor(fill)
            if (stroke != Color.TRANSPARENT) {
                setStroke(dp(1f), stroke)
            }
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.apply {
            setBackgroundDrawableResource(android.R.color.transparent)
            attributes = attributes.apply {
                gravity = Gravity.TOP
                width = WindowManager.LayoutParams.MATCH_PARENT
                y = dp(18f)
            }
            setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE or WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        }
        setFinishOnTouchOutside(true)

        val cardBg = if (isDark) 0xFF1A2030.toInt() else 0xFFFFFFFF.toInt()
        val cardStroke = if (isDark) 0xFF2D384F.toInt() else 0xFFE3EAF7.toInt()
        val inputBg = if (isDark) 0xFF232C40.toInt() else 0xFFF5F8FF.toInt()
        val inputStroke = if (isDark) 0xFF344260.toInt() else 0xFFDFE7F9.toInt()
        val textPrimary = if (isDark) 0xFFF2F5FA.toInt() else 0xFF1A2233.toInt()
        val textSecondary = if (isDark) 0xFFA2B0CA.toInt() else 0xFF5A6780.toInt()
        val brandBlue = 0xFF2F6BFF.toInt()

        val outer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12f), dp(4f), dp(12f), dp(8f))
        }

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = pillBg(cardBg, cardStroke, 16f)
            elevation = dp(8f).toFloat()
            setPadding(dp(14f), dp(12f), dp(14f), dp(12f))
        }

        // Header: Title + Domain toggle chip + Close
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val titleTv = TextView(this).apply {
            text = "🧠 随手查 · 大脑 & 联网"
            textSize = 14.5f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(textPrimary)
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }
        domainChip = TextView(this).apply {
            textSize = 12f
            setTypeface(typeface, Typeface.BOLD)
            setPadding(dp(10f), dp(4f), dp(10f), dp(4f))
            setOnClickListener {
                selectedDomain = if (selectedDomain == AskDomain.Personal) AskDomain.Work else AskDomain.Personal
                refreshChips()
            }
        }
        val closeX = TextView(this).apply {
            text = "✕"
            textSize = 15f
            setTextColor(textSecondary)
            setPadding(dp(12f), dp(4f), dp(4f), dp(4f))
            setOnClickListener { finish() }
        }
        header.addView(titleTv)
        header.addView(domainChip)
        header.addView(closeX)
        card.addView(header)

        // Mode chips strip
        val chipScroll = HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(8f) }
        }
        val chipRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        AskMode.entries.forEach { m ->
            val tv = TextView(this).apply {
                text = m.label
                textSize = 12.5f
                setTypeface(typeface, Typeface.BOLD)
                setPadding(dp(10f), dp(5f), dp(10f), dp(5f))
                layoutParams = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { rightMargin = dp(6f) }
                setOnClickListener {
                    selectedMode = m
                    refreshChips()
                }
            }
            modeButtons[m] = tv
            chipRow.addView(tv)
        }
        chipScroll.addView(chipRow)
        card.addView(chipScroll)

        // Input Row: Normal EditText (Xiaohe + Spacebar + Voice!) + Send button
        val inputRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(10f) }
        }
        editText = EditText(this).apply {
            hint = "正常按空格打字或语音说：问大脑、搜网页、写命令、记待办…"
            textSize = 14.5f
            setTextColor(textPrimary)
            setHintTextColor(textSecondary)
            background = pillBg(inputBg, inputStroke, 10f)
            setPadding(dp(10f), dp(9f), dp(10f), dp(9f))
            maxLines = 3
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
            imeOptions = EditorInfo.IME_ACTION_SEARCH
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                rightMargin = dp(8f)
            }
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_SEARCH || actionId == EditorInfo.IME_ACTION_SEND || actionId == EditorInfo.IME_ACTION_DONE) {
                    submitQuery()
                    true
                } else false
            }
        }
        sendButton = TextView(this).apply {
            text = "查询"
            textSize = 13.5f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            background = pillBg(brandBlue, radiusDp = 10f)
            setPadding(dp(14f), dp(9f), dp(14f), dp(9f))
            setOnClickListener { submitQuery() }
        }
        inputRow.addView(editText)
        inputRow.addView(sendButton)
        card.addView(inputRow)

        // Result Container (initially GONE)
        resultContainer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(10f) }
        }
        badgeView = TextView(this).apply {
            textSize = 12f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(brandBlue)
        }
        resultContainer.addView(badgeView)

        val ansScroll = ScrollView(this).apply {
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                dp(150f)
            ).apply { topMargin = dp(6f) }
            background = pillBg(inputBg, inputStroke, 10f)
            setPadding(dp(10f), dp(8f), dp(10f), dp(8f))
        }
        answerView = TextView(this).apply {
            textSize = 13.5f
            setTextColor(textPrimary)
            setTextIsSelectable(true)
            setLineSpacing(dp(2f).toFloat(), 1.08f)
        }
        ansScroll.addView(answerView)
        resultContainer.addView(ansScroll)

        // Footer action buttons
        val footer = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(10f) }
        }
        primaryActionBtn = TextView(this).apply {
            text = "↵ 上屏"
            textSize = 13f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            background = pillBg(brandBlue, radiusDp = 9f)
            setPadding(dp(14f), dp(7f), dp(14f), dp(7f))
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { rightMargin = dp(8f) }
            setOnClickListener {
                if (currentAnswer.isEmpty()) return@setOnClickListener
                if (currentHasInternalIp) {
                    copyAnswerAndClose()
                } else {
                    commitAnswerAndClose()
                }
            }
        }
        secondaryActionBtn = TextView(this).apply {
            text = "📋 复制"
            textSize = 13f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(textPrimary)
            gravity = Gravity.CENTER
            background = pillBg(inputBg, inputStroke, 9f)
            setPadding(dp(12f), dp(7f), dp(12f), dp(7f))
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { rightMargin = dp(8f) }
            setOnClickListener {
                if (currentAnswer.isEmpty()) return@setOnClickListener
                if (currentHasInternalIp) {
                    commitAnswerAndClose()
                } else {
                    copyAnswerAndClose()
                }
            }
        }
        val clearBtn = TextView(this).apply {
            text = "清空"
            textSize = 12.5f
            setTextColor(textSecondary)
            setPadding(dp(10f), dp(7f), dp(10f), dp(7f))
            setOnClickListener {
                askJob?.cancel()
                currentAnswer = ""
                currentHasInternalIp = false
                editText.setText("")
                resultContainer.visibility = View.GONE
                editText.requestFocus()
                inputMethodManager.showSoftInput(editText, InputMethodManager.SHOW_IMPLICIT)
            }
        }
        footer.addView(primaryActionBtn)
        footer.addView(secondaryActionBtn)
        footer.addView(clearBtn)
        resultContainer.addView(footer)
        card.addView(resultContainer)

        outer.addView(card)
        setContentView(outer)
        refreshChips()
        processIntent(intent)

        editText.requestFocus()
        editText.postDelayed({
            inputMethodManager.showSoftInput(editText, InputMethodManager.SHOW_IMPLICIT)
        }, 80L)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        processIntent(intent)
    }

    private fun processIntent(intent: Intent) {
        selectedMode = AskMode.Auto
        selectedDomain = AskDomain.Personal // Always reset to personal on open
        currentAnswer = ""
        currentHasInternalIp = false
        resultContainer.visibility = View.GONE
        refreshChips()

        val initial = intent.getStringExtra(EXTRA_INITIAL_QUERY)?.trim().orEmpty()
        if (initial.isNotEmpty() && initial.length <= 220) {
            editText.setText(initial)
            editText.setSelection(initial.length)
            if (intent.getBooleanExtra(EXTRA_AUTO_RUN, false)) {
                submitQuery()
            }
        } else {
            editText.setText("")
        }
    }

    private fun refreshChips() {
        val brandBlue = 0xFF2F6BFF.toInt()
        val idleFill = if (isDark) 0xFF232C40.toInt() else 0xFFF2F6FF.toInt()
        val idleStroke = if (isDark) 0xFF344260.toInt() else 0xFFDFE7F9.toInt()
        val idleText = if (isDark) 0xFFC5D0E6.toInt() else 0xFF34425E.toInt()

        modeButtons.forEach { (m, tv) ->
            val active = (m == selectedMode)
            tv.background = if (active) pillBg(brandBlue, radiusDp = 12f) else pillBg(idleFill, idleStroke, 12f)
            tv.setTextColor(if (active) Color.WHITE else idleText)
        }
        if (selectedDomain == AskDomain.Work) {
            domainChip.text = "💼 工作域"
            domainChip.background = pillBg(0xFFE67E22.toInt(), radiusDp = 12f)
            domainChip.setTextColor(Color.WHITE)
        } else {
            domainChip.text = "🏠 个人域"
            domainChip.background = pillBg(idleFill, idleStroke, 12f)
            domainChip.setTextColor(idleText)
        }
    }

    private fun submitQuery() {
        val q = editText.text?.toString()?.trim().orEmpty()
        if (q.isEmpty()) {
            Toast.makeText(this, "请先输入问题或待办内容", Toast.LENGTH_SHORT).show()
            return
        }
        askJob?.cancel()
        currentAnswer = ""
        currentHasInternalIp = false
        resultContainer.visibility = View.VISIBLE
        badgeView.text = "⏳ 正在查询（${selectedDomain.label} · ${selectedMode.label}）…"
        answerView.text = "正在连接 Dev-Brain / Magpie，请稍候…"
        primaryActionBtn.isEnabled = false
        secondaryActionBtn.isEnabled = false
        sendButton.isEnabled = false

        val modeNow = selectedMode
        val domNow = selectedDomain
        askJob = scope.launch {
            val res = QuickAskEngine.ask(this@QuickAskActivity, q, modeNow, domNow)
            sendButton.isEnabled = true
            res.onSuccess { r ->
                currentAnswer = r.answer
                currentHasInternalIp = r.hasInternalIp
                val warn = if (r.hasInternalIp) " · ⚠️ 含内网地址" else ""
                badgeView.text = "${r.badge}（${r.elapsedMs}ms）$warn"
                val display = buildString {
                    append(r.answer)
                    if (r.sources.isNotEmpty()) {
                        append("\n\n来源：\n")
                        r.sources.forEach { append("• ").append(it).append("\n") }
                    }
                }.trimEnd()
                answerView.text = display
                primaryActionBtn.isEnabled = true
                secondaryActionBtn.isEnabled = true

                val brandBlue = 0xFF2F6BFF.toInt()
                if (r.hasInternalIp) {
                    primaryActionBtn.text = "⚠️ 含内网 · 复制"
                    primaryActionBtn.background = pillBg(0xFFE67E22.toInt(), radiusDp = 9f)
                    secondaryActionBtn.text = "仍要上屏"
                } else {
                    primaryActionBtn.text = "↵ 上屏"
                    primaryActionBtn.background = pillBg(brandBlue, radiusDp = 9f)
                    secondaryActionBtn.text = "📋 复制"
                }
            }.onFailure { err ->
                badgeView.text = "⚠️ 查询失败"
                answerView.text = err.message ?: "网络异常，请重试"
            }
        }
    }

    private fun copyAnswerAndClose() {
        clipboardManager.setPrimaryClip(ClipData.newPlainText("QuickAsk", currentAnswer))
        Toast.makeText(this, "✅ 已复制到剪贴板", Toast.LENGTH_SHORT).show()
        finish()
    }

    private fun commitAnswerAndClose() {
        // Also copy as safe backup, hand off to IME onStartInputView for automatic direct commit
        clipboardManager.setPrimaryClip(ClipData.newPlainText("QuickAsk", currentAnswer))
        QuickAskBridge.setPendingCommit(currentAnswer)
        finish()
    }

    override fun onDestroy() {
        super.onDestroy()
        askJob?.cancel()
        scope.cancel()
    }

    companion object {
        const val EXTRA_INITIAL_QUERY = "initial_query"
        const val EXTRA_AUTO_RUN = "auto_run"
    }
}
