/*
 * On-keyboard AI Assistant for Fcitx5-Android (any OpenAI-compatible API).
 * Supports polish, CN<->EN translate, polite/report rewrite, and post-ASR punctuation cleanup.
 *
 * Configuration:
 *   Place external staging file `Android/data/org.fcitx.fcitx5.android/files/config/ai-gateway.properties`
 *   (fields: url, apiKey, models, hotwords). On first load it is atomically imported into
 *   app-private `filesDir/ai/ai-gateway.properties` (mode 0600) and the external staging copy is removed.
 */
package org.fcitx.fcitx5.android.data.ai

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import timber.log.Timber
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.Properties

object AiAssistManager {

    private const val DEFAULT_API_URL = "https://api.openai.com/v1/chat/completions"
    private val DEFAULT_MODELS = listOf("gpt-4o-mini", "deepseek-chat")
    private const val DEFAULT_HOTWORDS =
        "Docker, Docker Compose, Kubernetes, Nginx, Flutter, Dart, Swift, Kotlin, " +
            "GitHub, Fcitx5, Rime, 小鹤双拼, 雾凇拼音, 万象, RustDesk, Tailscale, WebDAV, " +
            "OpenWrt, NAS, SSH, API, JSON, YAML, Lua, macOS, Android"

    data class GatewayConfig(
        val apiUrl: String,
        val apiKey: String,
        val models: List<String>,
        val hotwords: String
    )

    enum class Mode(val label: String) {
        Polish("✨ 一键润色"),
        Translate("🌐 译成地道英文 / 中文"),
        Polite("💬 高情商委婉回复"),
        Report("📊 简洁专业汇报"),
        AsrPolish("🎙️ 语音标点纠错")
    }

    private fun privateConfigFile(context: Context): File {
        val dir = File(context.filesDir, "ai")
        if (!dir.exists()) dir.mkdirs()
        return File(dir, "ai-gateway.properties")
    }

    private fun stagingConfigFile(context: Context): File? {
        val ext = context.getExternalFilesDir(null) ?: return null
        return File(ext, "config/ai-gateway.properties")
    }

    /**
     * Loads gateway config from app-private storage. If a one-time external staging
     * `config/ai-gateway.properties` exists, atomically imports it into private filesDir (0600)
     * and deletes the external staging copy.
     */
    fun loadConfig(context: Context): GatewayConfig? {
        val priv = privateConfigFile(context)
        val stage = stagingConfigFile(context)
        if (stage != null && stage.isFile) {
            runCatching {
                val staged = stage.readText(Charsets.UTF_8)
                if (staged.isNotBlank()) {
                    priv.writeText(staged, Charsets.UTF_8)
                    priv.setReadable(false, false)
                    priv.setReadable(true, true)
                    priv.setWritable(false, false)
                    priv.setWritable(true, true)
                }
                stage.delete()
            }.onFailure {
                Timber.w(it, "AiAssistManager: failed to import staged config")
            }
        }
        if (!priv.isFile) return null
        return runCatching {
            val props = Properties()
            priv.inputStream().use { props.load(it) }
            val apiKey = props.getProperty("apiKey")?.trim().orEmpty()
            if (apiKey.isEmpty()) return null
            val apiUrl = props.getProperty("url")?.trim().orEmpty().ifEmpty { DEFAULT_API_URL }
            val models = props.getProperty("models")
                ?.split(",")
                ?.map { it.trim() }
                ?.filter { it.isNotEmpty() }
                ?.takeIf { it.isNotEmpty() }
                ?: DEFAULT_MODELS
            val hotwords = props.getProperty("hotwords")?.trim().orEmpty().ifEmpty { DEFAULT_HOTWORDS }
            GatewayConfig(apiUrl, apiKey, models, hotwords)
        }.getOrNull()
    }

    fun hasKey(context: Context): Boolean = loadConfig(context) != null

    private fun hasCjk(s: String): Boolean = s.any { it in '\u4e00'..'\u9fff' }

    private fun systemPromptFor(mode: Mode, text: String, hotwords: String): String = when (mode) {
        Mode.Polish -> if (hasCjk(text)) {
            "你是中文书面语与技术表达润色专家。保持原意不变，优化语序、标点和用词，使其清晰专业、简洁自然，" +
                "中英文之间保留规范空格。不要扩写废话，只输出润色后的文本。"
        } else {
            "You are a concise technical editor. Polish the English text for clarity, grammar, and natural tone " +
                "while preserving original meaning. Output ONLY the polished text."
        }
        Mode.Translate -> if (hasCjk(text)) {
            "You are a concise bilingual software engineer translator. Translate the Chinese text into natural, " +
                "idiomatic English. Output ONLY the English translation, no explanation, no quotes."
        } else {
            "你是精炼的中英互译助手。把输入英文翻译为自然地道、简洁的简体中文，保留常见专业英文缩写。只输出中文译文，不要解释。"
        }
        Mode.Polite ->
            "你是高情商职场与日常沟通专家。将输入草稿改写为得体、礼貌、语气柔和有分寸且直达核心诉求的回复，" +
                "不生硬不卑微，不扩写废话。只输出改写后的最终文本。"
        Mode.Report ->
            "你是资深技术团队汇报编辑。将输入草稿改写为简洁专业的工作汇报：结论先行、逻辑清晰、重点突出、" +
                "中英文间保留规范空格。只输出改写后的最终文本。"
        Mode.AsrPolish ->
            "你是语音转写后处理助手。请对口述文本做轻量清理：1) 补全准确的中文/英文标点；" +
                "2) 去掉无意义口头禅（嗯、啊、那个）；3) 按发音纠正常见热词写法：$hotwords；" +
                "4) 严格忠实原意，绝不擅自改写或扩写。只输出修正后的最终文本。"
    }

    suspend fun run(
        context: Context,
        mode: Mode,
        input: String,
        timeoutMs: Int = 7000
    ): Result<String> = withContext(Dispatchers.IO) {
        val text = input.trim()
        if (text.isEmpty()) return@withContext Result.failure(IllegalArgumentException("empty input"))
        val cfg = loadConfig(context)
            ?: return@withContext Result.failure(IllegalStateException("未配置 AI 网关（config/ai-gateway.properties）"))

        val sysPrompt = systemPromptFor(mode, text, cfg.hotwords)
        var lastError: Throwable? = null

        for (model in cfg.models) {
            var conn: HttpURLConnection? = null
            try {
                conn = (URL(cfg.apiUrl).openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    connectTimeout = timeoutMs.coerceAtMost(4000)
                    readTimeout = timeoutMs
                    doOutput = true
                    setRequestProperty("Authorization", "Bearer ${cfg.apiKey}")
                    setRequestProperty("Content-Type", "application/json; charset=utf-8")
                    setRequestProperty("User-Agent", "fcitx5-android-ai/1.0")
                }
                val body = JSONObject().apply {
                    put("model", model)
                    put("max_tokens", if (mode == Mode.AsrPolish) 300 else 420)
                    put("temperature", 0.15)
                    put(
                        "messages",
                        JSONArray().apply {
                            put(JSONObject().put("role", "system").put("content", sysPrompt))
                            put(JSONObject().put("role", "user").put("content", text))
                        }
                    )
                }.toString()
                conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }

                val code = conn.responseCode
                if (code in 200..299) {
                    val raw = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
                    val json = JSONObject(raw)
                    val content = json.optJSONArray("choices")
                        ?.optJSONObject(0)
                        ?.optJSONObject("message")
                        ?.optString("content", "")
                        ?.trim()
                        .orEmpty()
                    if (content.isNotEmpty()) {
                        val cleaned = if (content.length >= 2 &&
                            content.first() == content.last() &&
                            content.first() in charArrayOf('"', '\'', '“', '”')
                        ) {
                            content.substring(1, content.length - 1).trim()
                        } else {
                            content
                        }
                        return@withContext Result.success(cleaned)
                    }
                }
                lastError = RuntimeException("HTTP $code")
            } catch (t: Throwable) {
                lastError = t
                Timber.w(t, "AiAssistManager: model=$model failed")
            } finally {
                conn?.disconnect()
            }
        }
        Result.failure(lastError ?: RuntimeException("AI 请求超时"))
    }
}
