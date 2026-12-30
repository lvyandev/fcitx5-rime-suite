/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 * On-device Quick Ask Engine (Optional MCP Knowledge Base + Optional MCP Web Search + Command Gen + Notes).
 * Reads `devBrainMcpUrl`, `webSearchMcpUrl`, `url`, `apiKey`, `models` from app-private ai-gateway.properties.
 * Strict domain isolation: personal (default) vs work (explicit user toggle).
 */
package org.fcitx.fcitx5.android.data.ai

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import timber.log.Timber
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.Properties

object QuickAskBridge {
    @Volatile
    private var pendingCommitText: String? = null
    @Volatile
    private var pendingCommitTs: Long = 0L

    fun setPendingCommit(text: String) {
        pendingCommitText = text
        pendingCommitTs = System.currentTimeMillis()
    }

    fun consumePendingCommit(): String? {
        val txt = pendingCommitText ?: return null
        val age = System.currentTimeMillis() - pendingCommitTs
        pendingCommitText = null
        pendingCommitTs = 0L
        return if (age in 0..15_000L && txt.isNotEmpty()) txt else null
    }
}

object QuickAskEngine {

    private data class AskConfig(
        val apiUrl: String,
        val apiKey: String,
        val models: List<String>,
        val devBrainMcpUrl: String,
        val webSearchMcpUrl: String,
        val deviceId: String
    )

    enum class AskMode(val id: String, val label: String) {
        Auto("auto", "⚡ 智能"),
        Brain("brain", "🧠 大脑"),
        Web("web", "🌐 联网"),
        Cmd("cmd", "🤖 命令"),
        Note("note", "📌 记待办")
    }

    enum class AskDomain(val id: String, val label: String) {
        Personal("personal", "🏠 个人域"),
        Work("work", "💼 工作域")
    }

    data class AskResult(
        val answer: String,
        val modeUsed: AskMode,
        val domain: AskDomain,
        val badge: String,
        val sources: List<String> = emptyList(),
        val hasInternalIp: Boolean = false,
        val elapsedMs: Long = 0L
    )

    private val internalIpRegex = Regex(
        """\b(?:10\.\d{1,3}\.\d{1,3}\.\d{1,3}|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d{1,3}\.\d{1,3}|192\.168\.\d{1,3}\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3})\b"""
    )
    private val cmdIntentRegex = Regex(
        """(命令|shell|bash|zsh|sql|正则|regex|awk|sed|grep|curl|docker|git\s|find\s|chmod|chown|systemctl|查.{0,8}端口|找.{0,10}文件|清理.{0,8}(?:日志|缓存|容器)|怎么写.{0,8}(?:命令|脚本|正则|sql))""",
        RegexOption.IGNORE_CASE
    )
    private val notePrefixRegex = Regex(
        """^(?:记待办|记一下|记一条|待办|备忘|记住|todo|note)[:：\s]+(.+)$""",
        setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL)
    )
    private val noteQueryRegex = Regex(
        """(待办|todo|任务|提醒|备忘|未完成|要做的|计划|note)""",
        RegexOption.IGNORE_CASE
    )
    private val brainIntentRegex = Regex(
        """(我的|家里|公司|上次|之前|我们|待办|端口|内网|ip|服务器|工作站|路由器|电脑|手机|部署|服务|账号|配置|规则|规范|死锁|同步|词库|fcitx|rime|clip|rustdesk)""",
        RegexOption.IGNORE_CASE
    )
    private val fillerRegex = Regex(
        """(请问|帮我|查一下|查下|看看|告诉我|是什么|是多少|怎么|如何|有没有|有哪些|一下|吗|呢|呀|吧|的|了)"""
    )

    private fun loadConfig(context: Context): AskConfig? {
        if (!AiAssistManager.hasKey(context)) return null
        val priv = File(File(context.filesDir, "ai"), "ai-gateway.properties")
        if (!priv.isFile) return null
        return runCatching {
            val props = Properties()
            priv.inputStream().use { props.load(it) }
            val apiKey = props.getProperty("apiKey")?.trim().orEmpty()
            if (apiKey.isEmpty()) return null
            val apiUrl = props.getProperty("url")?.trim().orEmpty().ifEmpty { "https://api.openai.com/v1/chat/completions" }
            val models = props.getProperty("models")?.split(",")?.map { it.trim() }?.filter { it.isNotEmpty() }
                ?.takeIf { it.isNotEmpty() } ?: listOf("gpt-4o-mini", "deepseek-chat")
            val brainUrl = props.getProperty("devBrainMcpUrl")?.trim().orEmpty()
            val webUrl = props.getProperty("webSearchMcpUrl")?.trim().orEmpty()
            val dev = props.getProperty("deviceId")?.trim().orEmpty().ifEmpty { "android" }
            AskConfig(apiUrl, apiKey, models, brainUrl, webUrl, dev)
        }.getOrNull()
    }

    private fun cleanBm25(q: String): String {
        val c = fillerRegex.replace(q, " ")
            .replace(Regex("""[？?！!，,。.\s]+"""), " ")
            .trim()
        return if (c.length >= 2) c else q
    }

    private fun mcpCall(apiKey: String, url: String, toolName: String, arguments: JSONObject, timeoutMs: Int = 8000): String {
        var conn: HttpURLConnection? = null
        try {
            conn = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = timeoutMs.coerceAtMost(4500)
                readTimeout = timeoutMs
                doOutput = true
                setRequestProperty("Authorization", "Bearer $apiKey")
                setRequestProperty("Content-Type", "application/json; charset=utf-8")
                setRequestProperty("Accept", "application/json, text/event-stream")
                setRequestProperty("User-Agent", "fcitx5-android-ask/1.0")
            }
            val payload = JSONObject().apply {
                put("jsonrpc", "2.0")
                put("id", 1)
                put("method", "tools/call")
                put("params", JSONObject().apply {
                    put("name", toolName)
                    put("arguments", arguments)
                })
            }.toString()
            conn.outputStream.use { it.write(payload.toByteArray(Charsets.UTF_8)) }
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val raw = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty()
            if (code !in 200..299) throw RuntimeException("MCP HTTP $code")
            val json = JSONObject(raw)
            val result = json.optJSONObject("result") ?: return ""
            val contentArr = result.optJSONArray("content") ?: return ""
            val sb = StringBuilder()
            for (i in 0 until contentArr.length()) {
                val item = contentArr.optJSONObject(i) ?: continue
                val t = item.optString("text", "")
                if (t.isNotEmpty()) {
                    if (sb.isNotEmpty()) sb.append("\n")
                    sb.append(t)
                }
            }
            if (result.optBoolean("isError", false)) {
                throw RuntimeException(sb.toString().take(160).ifEmpty { "MCP tool error" })
            }
            return sb.toString()
        } finally {
            conn?.disconnect()
        }
    }

    private fun callLlm(cfg: AskConfig, sysPrompt: String, userMsg: String, maxTokens: Int = 280, timeoutMs: Int = 10000): String {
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
                    setRequestProperty("User-Agent", "fcitx5-android-ask/1.0")
                }
                val body = JSONObject().apply {
                    put("model", model)
                    put("max_tokens", maxTokens)
                    put("temperature", 0.15)
                    put("messages", JSONArray().apply {
                        put(JSONObject().put("role", "system").put("content", sysPrompt))
                        put(JSONObject().put("role", "user").put("content", userMsg))
                    })
                }.toString()
                conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
                val code = conn.responseCode
                if (code in 200..299) {
                    val raw = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
                    val json = JSONObject(raw)
                    val out = json.optJSONArray("choices")
                        ?.optJSONObject(0)
                        ?.optJSONObject("message")
                        ?.optString("content", "")
                        ?.trim()
                        .orEmpty()
                    if (out.isNotEmpty()) return out
                }
                lastErr = RuntimeException("LLM HTTP $code")
            } catch (t: Throwable) {
                lastErr = t
                Timber.w(t, "QuickAskEngine: model=$model failed")
            } finally {
                conn?.disconnect()
            }
        }
        throw lastErr ?: RuntimeException("AI 请求超时")
    }

    private suspend fun queryDevBrain(cfg: AskConfig, query: String, domain: AskDomain): Triple<List<String>, List<String>, Int> =
        coroutineScope {
            if (cfg.devBrainMcpUrl.isEmpty()) return@coroutineScope Triple(emptyList(), emptyList(), 0)
            val bm25 = cleanBm25(query)
            val wantNotes = noteQueryRegex.containsMatchIn(query) || query.length <= 6

            val memDef = async(Dispatchers.IO) {
                runCatching {
                    mcpCall(
                        cfg.apiKey, cfg.devBrainMcpUrl, "memory_search",
                        JSONObject().apply {
                            put("query", bm25)
                            put("domain", domain.id)
                            put("cross_project", true)
                            put("limit", 6)
                        },
                        timeoutMs = 7000
                    )
                }.getOrDefault("")
            }
            val kbDef = if (domain == AskDomain.Personal) {
                async(Dispatchers.IO) {
                    runCatching {
                        mcpCall(
                            cfg.apiKey, cfg.devBrainMcpUrl, "kb_search",
                            JSONObject().apply {
                                put("query", bm25)
                                put("limit", 4)
                            },
                            timeoutMs = 7000
                        )
                    }.getOrDefault("")
                }
            } else null

            val noteDef = if (wantNotes || domain == AskDomain.Work) {
                async(Dispatchers.IO) {
                    runCatching {
                        mcpCall(
                            cfg.apiKey, cfg.devBrainMcpUrl, "note_list",
                            JSONObject().apply {
                                put("domain", domain.id)
                                put("status", "open")
                                put("limit", 10)
                            },
                            timeoutMs = 7000
                        )
                    }.getOrDefault("")
                }
            } else null

            val memRaw = memDef.await()
            val kbRaw = kbDef?.await().orEmpty()
            val noteRaw = noteDef?.await().orEmpty()

            val chunks = mutableListOf<String>()
            val sources = mutableListOf<String>()
            var hits = 0

            runCatching {
                val arr = JSONArray(memRaw.ifBlank { "[]" })
                for (i in 0 until arr.length().coerceAtMost(5)) {
                    val m = arr.optJSONObject(i) ?: continue
                    hits++
                    val pid = m.optString("project_id", domain.id)
                    val mid = m.optString("id", "")
                    val content = m.optString("content", "").trim().take(850)
                    chunks.add("[记忆 #$mid | $pid] $content")
                    sources.add("记忆 #$mid ($pid)")
                }
            }
            runCatching {
                val arr = JSONArray(kbRaw.ifBlank { "[]" })
                for (i in 0 until arr.length().coerceAtMost(3)) {
                    val k = arr.optJSONObject(i) ?: continue
                    hits++
                    val rel = k.optString("rel_path", "").ifEmpty { k.optString("title", "KB") }
                    val snip = k.optString("snippet", "").ifEmpty { k.optString("content", "") }.trim().take(480)
                    chunks.add("[知识库 $rel] $snip")
                    sources.add("知识库: $rel")
                }
            }
            runCatching {
                val arr = JSONArray(noteRaw.ifBlank { "[]" })
                val tokens = query.lowercase().split(Regex("\\s+")).filter { it.length >= 2 }
                var added = 0
                for (i in 0 until arr.length()) {
                    if (added >= 6) break
                    val n = arr.optJSONObject(i) ?: continue
                    val title = n.optString("title", "").trim()
                    val content = n.optString("content", "").trim()
                    val hay = "$title $content".lowercase()
                    if (wantNotes || tokens.any { hay.contains(it) }) {
                        hits++
                        added++
                        val nid = n.optString("id", "")
                        val pid = n.optString("project_id", domain.id)
                        chunks.add("[待办 #$nid | $pid] $title：${content.take(260)}")
                        sources.add("待办 #$nid: ${title.ifEmpty { content.take(20) }}")
                    }
                }
            }
            Triple(chunks, sources, hits)
        }

    suspend fun ask(
        context: Context,
        rawQuery: String,
        mode: AskMode = AskMode.Auto,
        domain: AskDomain = AskDomain.Personal
    ): Result<AskResult> = withContext(Dispatchers.IO) {
        val t0 = System.currentTimeMillis()
        val query = rawQuery.trim()
        if (query.isEmpty()) return@withContext Result.failure(IllegalArgumentException("请输入问题"))
        val cfg = loadConfig(context)
            ?: return@withContext Result.failure(IllegalStateException("未配置 AI 网关（config/ai-gateway.properties）"))

        runCatching {
            val domLabel = if (domain == AskDomain.Work) "工作域" else "个人域"
            var effectiveMode = mode
            var noteBody = query

            if (mode == AskMode.Auto) {
                val mNote = notePrefixRegex.matchEntire(query)
                if (mNote != null && cfg.devBrainMcpUrl.isNotEmpty()) {
                    effectiveMode = AskMode.Note
                    noteBody = mNote.groupValues[1].trim()
                } else if (cmdIntentRegex.containsMatchIn(query)) {
                    effectiveMode = AskMode.Cmd
                } else if (cfg.devBrainMcpUrl.isNotEmpty() && (domain == AskDomain.Work || brainIntentRegex.containsMatchIn(query))) {
                    effectiveMode = AskMode.Brain
                } else {
                    effectiveMode = AskMode.Web
                }
            }

            if (effectiveMode == AskMode.Cmd) {
                val cmd = AiAssistManager.run(context, AiAssistManager.Mode.Cmd, query, timeoutMs = 10000).getOrThrow()
                return@runCatching AskResult(
                    answer = cmd,
                    modeUsed = AskMode.Cmd,
                    domain = domain,
                    badge = "🤖 AI 命令生成",
                    hasInternalIp = internalIpRegex.containsMatchIn(cmd),
                    elapsedMs = System.currentTimeMillis() - t0
                )
            }

            if (effectiveMode == AskMode.Note) {
                if (cfg.devBrainMcpUrl.isEmpty()) {
                    return@runCatching AskResult(
                        answer = "尚未在 ai-gateway.properties 中配置 devBrainMcpUrl。",
                        modeUsed = AskMode.Note,
                        domain = domain,
                        badge = "⚠️ 未配置知识中枢 MCP",
                        elapsedMs = System.currentTimeMillis() - t0
                    )
                }
                val cleanNote = noteBody.ifEmpty { query }
                val firstLine = cleanNote.lineSequence().firstOrNull()?.trim().orEmpty()
                val title = if (firstLine.length > 28) firstLine.take(28) + "…" else firstLine
                val proj = if (domain == AskDomain.Work) "work/shared" else "shared"
                val raw = mcpCall(
                    cfg.apiKey, cfg.devBrainMcpUrl, "note_upsert",
                    JSONObject().apply {
                        put("domain", domain.id)
                        put("project_id", proj)
                        put("title", title)
                        put("content", cleanNote)
                        put("status", "pending")
                        put("source_host", cfg.deviceId)
                    },
                    timeoutMs = 8000
                )
                val noteId = runCatching {
                    val id = JSONObject(raw).optInt("id", 0)
                    if (id > 0) " #$id" else ""
                }.getOrDefault("")
                return@runCatching AskResult(
                    answer = "已写入${domLabel}云端待办${noteId}：\n$cleanNote",
                    modeUsed = AskMode.Note,
                    domain = domain,
                    badge = "📌 已记入${domLabel}待办${noteId}",
                    sources = listOf("MCP $domLabel ($proj)"),
                    elapsedMs = System.currentTimeMillis() - t0
                )
            }

            if (effectiveMode == AskMode.Brain) {
                val (chunks, sources, hits) = queryDevBrain(cfg, query, domain)
                if (hits == 0 && mode == AskMode.Auto && domain == AskDomain.Personal && !noteQueryRegex.containsMatchIn(query)) {
                    effectiveMode = AskMode.Web
                } else if (hits == 0) {
                    return@runCatching AskResult(
                        answer = "在${domLabel}中未检索到与「$query」直接相关的记忆或待办。可切到「🌐 联网」或换关键词重试。",
                        modeUsed = AskMode.Brain,
                        domain = domain,
                        badge = "🧠 $domLabel · 0 条命中",
                        elapsedMs = System.currentTimeMillis() - t0
                    )
                } else {
                    val ctxBlob = chunks.joinToString("\n\n").take(5400)
                    val sysPrompt =
                        "你是用户的个人知识中枢助手（当前检索范围：$domLabel）。\n" +
                            "严格依据下方检索片段，用简洁纯文本中文回答（不要使用 ** 或 # 等 Markdown 符号，控制在 2–5 行、180 字以内，结论与关键数值/端口/步骤先行，绝不编造片段中不存在的信息）。"
                    val ans = callLlm(cfg, sysPrompt, "用户问题：$query\n\n检索片段：\n$ctxBlob", maxTokens = 280)
                    return@runCatching AskResult(
                        answer = ans,
                        modeUsed = AskMode.Brain,
                        domain = domain,
                        badge = "🧠 $domLabel · $hits 条命中",
                        sources = sources.take(4),
                        hasInternalIp = internalIpRegex.containsMatchIn(ans),
                        elapsedMs = System.currentTimeMillis() - t0
                    )
                }
            }

            val webRaw = if (cfg.webSearchMcpUrl.isNotEmpty()) {
                runCatching {
                    mcpCall(
                        cfg.apiKey, cfg.webSearchMcpUrl, "web_search",
                        JSONObject().apply {
                            put("query", query)
                            put("count", 5)
                            put("search_context_size", "low")
                        },
                        timeoutMs = 10000
                    )
                }.getOrDefault("")
            } else ""

            val sources = webRaw.lineSequence()
                .filter { Regex("""^\d+\.\s+""").containsMatchIn(it) && it.contains("http") }
                .map { it.trim().take(120) }
                .take(3)
                .toList()

            val ans = if (webRaw.isBlank()) {
                callLlm(
                    cfg,
                    "你是简洁高效的中文问答助手。用纯文本 2–5 行直击要点回答，不加 ** 星号 Markdown，不废话。",
                    query,
                    maxTokens = 260
                )
            } else {
                callLlm(
                    cfg,
                    "你是极速联网速查助手。结合下方最新搜索结果，用简洁纯文本中文回答（不要使用 ** 或 # 等 Markdown 符号，控制在 3–5 行、180 字以内，结论/版本/日期/核心原因先行，不废话）。",
                    "问题：$query\n\n搜索结果：\n${webRaw.take(4200)}",
                    maxTokens = 260
                )
            }
            AskResult(
                answer = ans,
                modeUsed = AskMode.Web,
                domain = domain,
                badge = if (sources.isEmpty()) "✨ AI 回答" else "🌐 实时联网 · ${sources.size} 个来源",
                sources = sources,
                hasInternalIp = internalIpRegex.containsMatchIn(ans),
                elapsedMs = System.currentTimeMillis() - t0
            )
        }
    }
}
