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
import android.util.Base64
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
    private val DEFAULT_VISION_MODELS = listOf("gpt-4o-mini")
    private val CJK_WORD_RE = Regex("^[\\u4e00-\\u9fff]{2,6}$")
    private const val DEFAULT_HOTWORDS =
        "Docker, Docker Compose, Kubernetes, Nginx, Flutter, Dart, Swift, Kotlin, " +
            "GitHub, Fcitx5, Rime, 小鹤双拼, 雾凇拼音, 万象, RustDesk, Tailscale, WebDAV, " +
            "OpenWrt, NAS, SSH, API, JSON, YAML, Lua, macOS, Android"

    data class GatewayConfig(
        val apiUrl: String,
        val apiKey: String,
        val models: List<String>,
        val visionModels: List<String>,
        val hotwords: String
    )

    enum class Mode(val label: String) {
        Polish("✨ 智能纠错与润色"),
        Translate("🌐 译成地道英文 / 中文"),
        Cmd("🤖 AI 生成命令（Shell/SQL/正则）"),
        Polite("💬 高情商委婉回复"),
        Report("📝 AI 改写为工作汇报"),
        AsrPolish("🎙️ 语音标点纠错")
    }

    data class AiResult(
        val text: String,
        val fixes: List<String> = emptyList(),
        val tip: String = ""
    )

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
            val visionModels = props.getProperty("visionModels")
                ?.split(",")
                ?.map { it.trim() }
                ?.filter { it.isNotEmpty() }
                ?.takeIf { it.isNotEmpty() }
                ?: DEFAULT_VISION_MODELS
            val hotwords = props.getProperty("hotwords")?.trim().orEmpty().ifEmpty { DEFAULT_HOTWORDS }
            GatewayConfig(apiUrl, apiKey, models, visionModels, hotwords)
        }.getOrNull()
    }

    fun hasKey(context: Context): Boolean = loadConfig(context) != null

    private fun hasCjk(s: String): Boolean = s.any { it in '\u4e00'..'\u9fff' }

    private fun systemPromptFor(mode: Mode, text: String, hotwords: String): String = when (mode) {
        Mode.Polish -> if (hasCjk(text)) {
            "你是中文输入法（小鹤双拼/语音）智能纠错与润色助手。用户输入常出现同音/近音错别字、误选词、漏字或标点缺失。\n" +
                "请仔细结合语境判断并修正：\n" +
                "1) 首先找出并纠正所有明显的同音/近音错别字与误选词（如「沃德」→「我的」、「以经」→「已经」、「接扣」→「接口」、「登陆」→「登录」、「在/再」、「的/得/地」、语境明显不通的音译人名/生僻词还原为最自然的常见词）；\n" +
                "2) 顺手优化语序、补全恰当标点、中英文间留规范空格，保持原意不编造事实、不扩写废话；\n" +
                "3) 若原文存在歧义词（如「沃德」也可能指 Word）、疑似专有名词或明显残缺需用户确认，在 tip 字段用极简一句话提醒（无则空字符串）。\n" +
                "严格只输出一行合法 JSON（不要 markdown 代码块），格式：\n" +
                "{\"text\":\"修正润色后的最终文本\",\"fixes\":[\"原词→改后\"],\"tip\":\"可选极简提醒，无则空字符串\"}"
        } else {
            "You are a concise technical proofreader and editor. Fix typos, grammar, and awkward phrasing " +
                "while preserving original meaning. Output ONLY a single-line valid JSON object (no markdown fences): " +
                "{\"text\":\"corrected text\",\"fixes\":[\"old→new\"],\"tip\":\"optional brief note or empty string\"}"
        }
        Mode.Translate -> if (hasCjk(text)) {
            "You are a concise bilingual software engineer translator. First silently fix any obvious Chinese pinyin/homophone typos " +
                "(e.g. 沃德→我的, 接扣→接口), then translate into natural, idiomatic English. Output ONLY the English translation, no explanation, no quotes."
        } else {
            "你是精炼的中英互译助手。先识别并修正原文中的拼写错误，再翻译为自然地道、简洁的简体中文，保留常见专业英文缩写。只输出中文译文，不要解释。"
        }
        Mode.Cmd ->
            "You are an expert macOS/Linux/DevOps engineer. First silently fix any obvious Chinese pinyin/homophone typos, " +
                "then convert the user's request into a SINGLE ready-to-run Shell command, regex, SQL, jq, git, or docker one-liner. " +
                "Output ONLY the raw command/expression itself. No markdown backticks, no explanation, no prefix."
        Mode.Polite ->
            "你是高情商职场与日常沟通专家。先自动纠正输入中的同音错别字/误选词（如「沃德」→「我的」），" +
                "再将草稿改写为得体、礼貌、语气柔和有分寸且直达核心诉求的回复，不生硬不卑微，不扩写废话。只输出改写后的最终文本。"
        Mode.Report ->
            "你是资深技术团队汇报编辑。先自动纠正输入中的同音错别字与误选词，再将零散内容改写为结论先行、条理清晰的简洁工作汇报" +
                "（包含结论/进展与后续动作，中英文间留规范空格，不虚构未提及的数据）。只输出改写后的最终文本。"
        Mode.AsrPolish ->
            "你是语音转写后处理助手。请对口述文本做轻量清理：1) 补全准确的中文/英文标点；" +
                "2) 去掉无意义口头禅（嗯、啊、那个）；3) 按发音纠正常见同音错别字与热词写法：$hotwords；" +
                "4) 严格忠实原意，绝不擅自改写或扩写。只输出修正后的最终文本。"
    }

    private fun stripQuotes(s: String): String {
        val t = s.trim()
        return if (t.length >= 2 && t.first() == t.last() && t.first() in charArrayOf('"', '\'', '“', '”')) {
            t.substring(1, t.length - 1).trim()
        } else {
            t
        }
    }

    private fun parseStructuredResult(raw: String, fallbackInput: String): AiResult {
        var s = raw.trim()
        if (s.startsWith("```")) {
            s = s.lines().filterNot { it.trim().startsWith("```") }.joinToString("\n").trim()
        }
        val firstBrace = s.indexOf('{')
        val lastBrace = s.lastIndexOf('}')
        if (firstBrace >= 0 && lastBrace > firstBrace) {
            val slice = s.substring(firstBrace, lastBrace + 1)
            runCatching {
                val obj = JSONObject(slice)
                val outText = obj.optString("text", "").trim()
                val fixesArr = obj.optJSONArray("fixes")
                val fixes = mutableListOf<String>()
                if (fixesArr != null) {
                    for (i in 0 until fixesArr.length()) {
                        val f = fixesArr.optString(i, "").trim()
                        if (f.isNotEmpty()) fixes.add(f)
                    }
                }
                val tip = obj.optString("tip", "").trim()
                if (outText.isNotEmpty()) {
                    return AiResult(text = outText, fixes = fixes, tip = tip)
                }
            }
        }
        val cleaned = stripQuotes(s)
        return AiResult(text = cleaned.ifEmpty { fallbackInput })
    }

    suspend fun runDetailed(
        context: Context,
        mode: Mode,
        input: String,
        timeoutMs: Int = 9500
    ): Result<AiResult> = withContext(Dispatchers.IO) {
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
                    connectTimeout = timeoutMs.coerceAtMost(4500)
                    readTimeout = timeoutMs
                    doOutput = true
                    setRequestProperty("Authorization", "Bearer ${cfg.apiKey}")
                    setRequestProperty("Content-Type", "application/json; charset=utf-8")
                    setRequestProperty("User-Agent", "fcitx5-android-ai/1.1")
                }
                val body = JSONObject().apply {
                    put("model", model)
                    put("max_tokens", if (mode == Mode.AsrPolish) 300 else 460)
                    put("temperature", 0.12)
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
                        val parsed = if (mode == Mode.Polish) {
                            parseStructuredResult(content, text).also { r ->
                                if (r.fixes.isNotEmpty()) recordTypoFeedback(context, r.fixes)
                            }
                        } else if (mode == Mode.Cmd) {
                            var cmd = content.trim()
                            if (cmd.startsWith("```")) {
                                cmd = cmd.lines().filterNot { it.trim().startsWith("```") }.joinToString("\n").trim()
                            }
                            if (cmd.length >= 2 && cmd.first() == '`' && cmd.last() == '`') {
                                cmd = cmd.substring(1, cmd.length - 1).trim()
                            }
                            AiResult(text = cmd)
                        } else {
                            AiResult(text = stripQuotes(content))
                        }
                        return@withContext Result.success(parsed)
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

    suspend fun run(
        context: Context,
        mode: Mode,
        input: String,
        timeoutMs: Int = 9500
    ): Result<String> = runDetailed(context, mode, input, timeoutMs).map { it.text }

    private fun recordTypoFeedback(context: Context, fixes: List<String>) {
        runCatching {
            val ext = context.getExternalFilesDir(null) ?: return
            val dir = File(ext, "data/rime")
            if (!dir.isDirectory) return
            val nowSec = System.currentTimeMillis() / 1000L
            val lines = mutableListOf<String>()
            for (raw in fixes) {
                val parts = raw.trim().split(Regex("\\s*(?:→|->|=>)\\s*"), limit = 2)
                if (parts.size != 2) continue
                val wrong = parts[0].trim()
                val right = parts[1].trim()
                if (wrong != right && CJK_WORD_RE.matches(wrong) && CJK_WORD_RE.matches(right)) {
                    val obj = JSONObject()
                        .put("ts", nowSec)
                        .put("dev", "android")
                        .put("wrong", wrong)
                        .put("right", right)
                    lines.add(obj.toString())
                }
            }
            if (lines.isNotEmpty()) {
                val file = File(dir, "ai_typo_feedback.jsonl")
                file.appendText(lines.joinToString("\n") + "\n", Charsets.UTF_8)
            }
        }.onFailure {
            Timber.w(it, "AiAssistManager: recordTypoFeedback failed")
        }
    }

    suspend fun runVoiceRewrite(
        context: Context,
        selectedText: String,
        spokenInstruction: String,
        timeoutMs: Int = 10000
    ): Result<String> = withContext(Dispatchers.IO) {
        val cfg = loadConfig(context)
            ?: return@withContext Result.failure(IllegalStateException("未配置 AI 网关密钥"))
        val sysPrompt =
            "你是高效文字编辑助手。用户选中了一段原文，并用语音下达了修改/处理要求。" +
                "请严格按用户的口头要求处理原文（改语气、精简、翻译、提取要点、改格式等），" +
                "只输出处理后的最终正文，不要解释、不要加前缀或引号。"
        val userMsg = "【原文】\n$selectedText\n\n【语音要求】\n$spokenInstruction"
        var lastErr: Throwable? = null
        for (model in cfg.models) {
            var conn: HttpURLConnection? = null
            try {
                conn = (URL(cfg.apiUrl).openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    connectTimeout = 4500
                    readTimeout = timeoutMs
                    doOutput = true
                    setRequestProperty("Authorization", "Bearer ${cfg.apiKey}")
                    setRequestProperty("Content-Type", "application/json; charset=utf-8")
                    setRequestProperty("User-Agent", "fcitx5-android-ai/1.2")
                }
                val body = JSONObject().apply {
                    put("model", model)
                    put("max_tokens", 560)
                    put("temperature", 0.2)
                    put(
                        "messages",
                        JSONArray().apply {
                            put(JSONObject().put("role", "system").put("content", sysPrompt))
                            put(JSONObject().put("role", "user").put("content", userMsg))
                        }
                    )
                }.toString()
                conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
                if (conn.responseCode in 200..299) {
                    val raw = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
                    val content = JSONObject(raw).optJSONArray("choices")
                        ?.optJSONObject(0)
                        ?.optJSONObject("message")
                        ?.optString("content", "")
                        ?.trim()
                        .orEmpty()
                    if (content.isNotEmpty()) {
                        return@withContext Result.success(stripQuotes(content))
                    }
                }
                lastErr = RuntimeException("HTTP ${conn.responseCode}")
            } catch (t: Throwable) {
                lastErr = t
            } finally {
                conn?.disconnect()
            }
        }
        Result.failure(lastErr ?: RuntimeException("语音改写超时"))
    }

    suspend fun runVisionOcr(
        context: Context,
        imageBytes: ByteArray,
        action: String = "ocr",
        timeoutMs: Int = 18000
    ): Result<String> = withContext(Dispatchers.IO) {
        val cfg = loadConfig(context)
            ?: return@withContext Result.failure(IllegalStateException("未配置 AI 网关密钥"))
        val prompt = when (action) {
            "translate" ->
                "请先准确识别图中所有可读文字，再将其翻译为自然流畅的简体中文（若原文为中文则译为地道英文）。" +
                    "只输出译文与必要换行，不加废话说明。"
            "explain" ->
                "请简洁精准地解读这张截图的核心内容（若是报错/日志/命令，直接给出原因与解决命令；若是信息图/对话，提炼要点）。" +
                    "使用简洁中文纯文本，不加寒暄。"
            else ->
                "请准确提取这张图片中的所有文字内容，按原始段落与换行排版输出。严禁遗漏数字/代码/网址，只输出提取的纯文本，不要任何解释。"
        }
        val b64 = Base64.encodeToString(imageBytes, Base64.NO_WRAP)
        val dataUrl = "data:image/png;base64,$b64"
        var lastErr: Throwable? = null

        for (model in cfg.visionModels) {
            var conn: HttpURLConnection? = null
            try {
                conn = (URL(cfg.apiUrl).openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    connectTimeout = 5000
                    readTimeout = timeoutMs
                    doOutput = true
                    setRequestProperty("Authorization", "Bearer ${cfg.apiKey}")
                    setRequestProperty("Content-Type", "application/json; charset=utf-8")
                    setRequestProperty("User-Agent", "fcitx5-android-ai/1.2")
                }
                val contentArr = JSONArray().apply {
                    put(JSONObject().put("type", "text").put("text", prompt))
                    put(
                        JSONObject()
                            .put("type", "image_url")
                            .put("image_url", JSONObject().put("url", dataUrl))
                    )
                }
                val body = JSONObject().apply {
                    put("model", model)
                    put("max_tokens", 800)
                    put("temperature", 0.1)
                    put(
                        "messages",
                        JSONArray().apply {
                            put(JSONObject().put("role", "user").put("content", contentArr))
                        }
                    )
                }.toString()
                conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
                val code = conn.responseCode
                if (code in 200..299) {
                    val raw = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
                    val text = JSONObject(raw).optJSONArray("choices")
                        ?.optJSONObject(0)
                        ?.optJSONObject("message")
                        ?.optString("content", "")
                        ?.trim()
                        .orEmpty()
                    if (text.isNotEmpty()) {
                        return@withContext Result.success(text)
                    }
                }
                lastErr = RuntimeException("HTTP $code")
            } catch (t: Throwable) {
                lastErr = t
                Timber.w(t, "AiAssistManager: vision model=$model failed")
            } finally {
                conn?.disconnect()
            }
        }
        Result.failure(lastErr ?: RuntimeException("截图识字超时"))
    }
}
