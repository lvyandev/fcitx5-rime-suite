/*
 * Native NAS WebDAV 3-device Rime sync manager (zero third-party sync apps, zero Scoped Storage friction)
 */
package org.fcitx.fcitx5.android.data.sync

import android.content.Context
import android.util.Base64
import android.util.Xml
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import org.fcitx.fcitx5.android.core.Action
import org.fcitx.fcitx5.android.core.FcitxDiagLog
import org.fcitx.fcitx5.android.daemon.FcitxConnection
import org.fcitx.fcitx5.android.data.clipboard.ClipboardManager
import org.xmlpull.v1.XmlPullParser
import timber.log.Timber
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.StringReader
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.Socket
import java.net.URI
import java.net.URL
import java.net.URLDecoder
import java.net.URLEncoder
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.Properties
import java.util.TimeZone
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

object NasRimeSyncManager {

    private const val PREF_NAME = "nas_rime_sync"
    private const val KEY_LAST_SYNC_MS = "last_sync_ms"
    private const val AUTO_SYNC_INTERVAL_MS = 4L * 60L * 60L * 1000L // 4 hours

    private val running = AtomicBoolean(false)

    data class Config(
        val baseUrl: String,
        val username: String,
        val password: String,
        val deviceId: String
    )

    data class SyncResult(
        val ok: Boolean,
        val skipped: Boolean = false,
        val pulled: Int = 0,
        val pushed: Int = 0,
        val message: String
    )

    private data class DavItem(
        val name: String,
        val isDir: Boolean,
        val lastModifiedMs: Long
    )

    private fun loadConfig(context: Context): Config? {
        val ext = context.getExternalFilesDir(null) ?: return null
        val file = File(ext, "config/nas-webdav.properties")
        if (!file.isFile) return null
        return try {
            val props = Properties()
            file.inputStream().use { props.load(it) }
            val url = props.getProperty("url")?.trim()?.trimEnd('/') ?: return null
            val user = props.getProperty("username")?.trim() ?: return null
            val pass = props.getProperty("password") ?: return null
            val dev = props.getProperty("deviceId")?.trim().orEmpty().ifEmpty { "oppo" }
            if (url.isEmpty() || user.isEmpty() || pass.isEmpty()) null
            else Config(url, user, pass, dev)
        } catch (e: Exception) {
            Timber.w(e, "NasRimeSync: failed to load config")
            null
        }
    }

    /**
     * Workaround for upstream librime + Android FUSE bug (librime#810/#1258):
     * UserDictManager::Restore() creates `.temp.userdb` and leveldb::DestroyDB() leaves
     * non-empty LOCK/LOG behind on FUSE, causing every subsequent Rime sync to fail with
     * `Error opening db '.temp' read-only` -> `failed synchronizing 1/2 user dicts`.
     */
    fun cleanStaleTempUserDb(context: Context, minAgeMs: Long = 0L): Boolean {
        val ext = context.getExternalFilesDir(null) ?: return false
        val tempDb = File(ext, "data/rime/.temp.userdb")
        if (!tempDb.exists()) return false
        if (minAgeMs > 0L) {
            val now = System.currentTimeMillis()
            val newestMtime = maxOf(
                tempDb.lastModified(),
                tempDb.listFiles()?.maxOfOrNull { it.lastModified() } ?: 0L
            )
            if (now - newestMtime < minAgeMs) return false
        }
        val deleted = runCatching { tempDb.deleteRecursively() }.getOrDefault(false)
        if (deleted || !tempDb.exists()) {
            Timber.i("NasRimeSync: cleaned stale Rime .temp.userdb")
            FcitxDiagLog.append(context, "rime-cleanup", "cleaned stale .temp.userdb (minAgeMs=$minAgeMs)")
            return true
        }
        Timber.w("NasRimeSync: failed to delete .temp.userdb")
        FcitxDiagLog.append(context, "rime-cleanup", "FAILED to delete .temp.userdb")
        return false
    }

    private suspend fun waitForRimeSyncSettle(
        rimeDir: File,
        userDbTxt: File,
        beforeMtime: Long,
        minWaitMs: Long = 1800L,
        maxWaitMs: Long = 5000L
    ) {
        val start = System.currentTimeMillis()
        val tempDb = File(rimeDir, ".temp.userdb")
        while (true) {
            delay(250L)
            val now = System.currentTimeMillis()
            val elapsed = now - start
            if (elapsed >= maxWaitMs) break
            if (elapsed < minWaitMs) continue
            val exported = userDbTxt.isFile && userDbTxt.lastModified() > beforeMtime
            val tempQuiet = if (!tempDb.exists()) {
                true
            } else {
                val newestTemp = maxOf(
                    tempDb.lastModified(),
                    tempDb.listFiles()?.maxOfOrNull { it.lastModified() } ?: 0L
                )
                (now - newestTemp) >= 750L
            }
            if (exported && tempQuiet) break
        }
    }

    suspend fun syncIfDue(context: Context, fcitx: FcitxConnection) {
        // Opportunistically sweep any `.temp.userdb` left by native 30-min RimeEngine::save()
        cleanStaleTempUserDb(context, minAgeMs = 8000L)
        val prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
        val last = prefs.getLong(KEY_LAST_SYNC_MS, 0L)
        val now = System.currentTimeMillis()
        if (now - last < AUTO_SYNC_INTERVAL_MS) return
        val res = syncNow(context, fcitx, silent = true)
        Timber.i("NasRimeSync(auto): ${res.message}")
    }

    suspend fun syncNow(context: Context, fcitx: FcitxConnection, silent: Boolean = false): SyncResult {
        if (!running.compareAndSet(false, true)) {
            return SyncResult(ok = false, skipped = true, message = "同步正在进行中")
        }
        return try {
            val cfg = loadConfig(context)
                ?: return SyncResult(ok = false, skipped = true, message = "未配置 NAS 同步文件")

            val ext = context.getExternalFilesDir(null)
                ?: return SyncResult(ok = false, message = "无法访问应用数据目录")
            val rimeDir = File(ext, "data/rime")
            val syncDir = File(rimeDir, "sync")
            val myUserDbTxt = File(File(syncDir, cfg.deviceId), "rime_ice.userdb.txt")

            withContext(Dispatchers.IO) {
                val uri = URI(cfg.baseUrl)
                val host = uri.host ?: "webdav.example.com"
                val port = when {
                    uri.port > 0 -> uri.port
                    uri.scheme.equals("https", ignoreCase = true) -> 443
                    else -> 80
                }
                if (!isTcpReachable(host, port, 3000)) {
                    return@withContext SyncResult(
                        ok = true,
                        skipped = true,
                        message = "同步服务器 ($host:$port) 当前不可达，已跳过"
                    )
                }

                // 1. Clean any leftover .temp.userdb, then trigger local Rime native sync to export fresh oppo/*.userdb.txt
                cleanStaleTempUserDb(context, minAgeMs = 0L)
                if (silent) {
                    FcitxDiagLog.suppressRoutineRimeTips(15_000L)
                }
                val beforeFirstExport = if (myUserDbTxt.isFile) myUserDbTxt.lastModified() else 0L
                val triggeredFirst = triggerLocalRimeSync(fcitx)
                if (triggeredFirst) {
                    waitForRimeSyncSettle(rimeDir, myUserDbTxt, beforeFirstExport)
                    cleanStaleTempUserDb(context, minAgeMs = 0L)
                }

                val authHeader = "Basic " + Base64.encodeToString(
                    "${cfg.username}:${cfg.password}".toByteArray(Charsets.UTF_8),
                    Base64.NO_WRAP
                )
                var pulled = 0
                var pushed = 0
                var pulledOtherDevice = false

                // 2. Pull other devices' userdb snapshots (*.userdb.txt only -> fast & clean Rime merge)
                for (devItem in propfind(cfg.baseUrl, "sync", authHeader)) {
                    if (!devItem.isDir || devItem.name == cfg.deviceId) continue
                    val localDevDir = File(syncDir, devItem.name)
                    for (fItem in propfind(cfg.baseUrl, "sync/${devItem.name}", authHeader)) {
                        if (fItem.isDir || !fItem.name.endsWith(".userdb.txt")) continue
                        val dst = File(localDevDir, fItem.name)
                        val localMtime = if (dst.exists()) dst.lastModified() else 0L
                        if (!dst.exists() || fItem.lastModifiedMs > localMtime + 2000L) {
                            if (downloadFile(cfg.baseUrl, "sync/${devItem.name}/${fItem.name}", dst, authHeader, fItem.lastModifiedMs)) {
                                pulled++
                                pulledOtherDevice = true
                            }
                        }
                    }
                }

                // 3. Upload local device userdb snapshots (sync/oppo/*.userdb.txt)
                val mySyncDir = File(syncDir, cfg.deviceId)
                if (mySyncDir.isDirectory) {
                    mkcolPath(cfg.baseUrl, "sync/${cfg.deviceId}", authHeader)
                    val remoteMap = propfind(cfg.baseUrl, "sync/${cfg.deviceId}", authHeader)
                        .filter { !it.isDir }
                        .associate { it.name to it.lastModifiedMs }
                    mySyncDir.listFiles()?.filter { it.isFile && it.name.endsWith(".userdb.txt") }?.forEach { f ->
                        val rm = remoteMap[f.name] ?: 0L
                        if (rm == 0L || f.lastModified() > rm + 2000L) {
                            if (uploadFile(cfg.baseUrl, "sync/${cfg.deviceId}/${f.name}", f, authHeader)) {
                                pushed++
                            }
                        }
                    }
                }

                // 4. Bidirectional mtime sync for custom phrases, pinned words, learned predictions, and cold_word_drop
                val biPairs = listOf(
                    File(rimeDir, "custom_phrase_double.txt") to "config/rime/custom_phrase_double.txt",
                    File(rimeDir, "pinned_words.dat") to "shared/pinned_words.dat",
                    File(rimeDir, "next_word_user.dat") to "shared/next_word_user.dat",
                    File(rimeDir, "rime_templates.txt") to "shared/rime_templates.txt",
                    File(rimeDir, "lua/cold_word_drop/drop_words.lua") to "shared/cold_word_drop/drop_words.lua",
                    File(rimeDir, "lua/cold_word_drop/hide_words.lua") to "shared/cold_word_drop/hide_words.lua",
                    File(rimeDir, "lua/cold_word_drop/reduce_freq_words.lua") to "shared/cold_word_drop/reduce_freq_words.lua"
                )
                val typoFb = File(rimeDir, "ai_typo_feedback.jsonl")
                if (typoFb.isFile && typoFb.length() > 0L) {
                    if (syncBidirectional(cfg.baseUrl, typoFb, "sync/${cfg.deviceId}/ai_typo_feedback.jsonl", authHeader) < 0) {
                        pushed++
                    }
                }
                var customPhrasePulled = false
                for ((localFile, relPath) in biPairs) {
                    val r = syncBidirectional(cfg.baseUrl, localFile, relPath, authHeader)
                    if (r > 0) {
                        pulled++
                        if (relPath.endsWith("custom_phrase_double.txt")) {
                            customPhrasePulled = true
                        }
                    } else if (r < 0) {
                        pushed++
                    }
                }

                // 4b. Cross-device bidirectional Pinned Snippets sync (shared/snippets.txt <-> OPPO Pinned Clipboard)
                val snippetsFile = File(ext, "config/shared-snippets.txt")
                val snipDelta = syncBidirectionalSnippets(cfg.baseUrl, snippetsFile, authHeader)
                if (snipDelta.first > 0) pulled += snipDelta.first
                if (snipDelta.second > 0) pushed += snipDelta.second

                // 5. If other devices' snapshots were pulled, run Rime sync once more to merge into userdb
                if (pulledOtherDevice) {
                    cleanStaleTempUserDb(context, minAgeMs = 0L)
                    if (silent) {
                        FcitxDiagLog.suppressRoutineRimeTips(15_000L)
                    }
                    val beforeSecondExport = if (myUserDbTxt.isFile) myUserDbTxt.lastModified() else 0L
                    if (triggerLocalRimeSync(fcitx)) {
                        waitForRimeSyncSettle(rimeDir, myUserDbTxt, beforeSecondExport)
                        cleanStaleTempUserDb(context, minAgeMs = 0L)
                    }
                }
                // 6. If custom_phrase_double.txt was updated from cloud, trigger Rime redeploy so new entries take effect immediately
                if (customPhrasePulled) {
                    if (silent) {
                        FcitxDiagLog.suppressRoutineRimeTips(12_000L)
                    }
                    triggerLocalRimeDeploy(fcitx)
                }

                context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
                    .edit()
                    .putLong(KEY_LAST_SYNC_MS, System.currentTimeMillis())
                    .apply()

                val msg = "三端同步完成：拉取 $pulled 项，上传 $pushed 项"
                Timber.i("NasRimeSync: $msg (localRimeSync=$triggeredFirst, silent=$silent)")
                if (pulled > 0 || pushed > 0) {
                    FcitxDiagLog.append(context, "nas-sync", "$msg (silent=$silent)")
                }
                SyncResult(ok = true, pulled = pulled, pushed = pushed, message = msg)
            }
        } catch (e: Exception) {
            Timber.e(e, "NasRimeSync: failed")
            FcitxDiagLog.append(context, "nas-sync", "同步失败：${e.javaClass.simpleName}: ${e.message}")
            SyncResult(ok = false, message = "同步失败：${e.message ?: e.javaClass.simpleName}")
        } finally {
            cleanStaleTempUserDb(context, minAgeMs = 3000L)
            running.set(false)
        }
    }

    private suspend fun syncBidirectionalSnippets(
        baseUrl: String,
        localCacheFile: File,
        authHeader: String
    ): Pair<Int, Int> {
        var pulledCount = 0
        var pushedCount = 0
        return try {
            val relPath = "shared/snippets.txt"
            // Pull latest remote snippets file if available
            val remoteMtime = remoteMtime(baseUrl, relPath, authHeader)
            val remoteLines = linkedSetOf<String>()
            if (remoteMtime != null && downloadFile(baseUrl, relPath, localCacheFile, authHeader, remoteMtime)) {
                localCacheFile.readLines(Charsets.UTF_8).forEach { raw ->
                    val s = raw.trim()
                    if (s.isNotEmpty() && !s.startsWith("#")) {
                        val parts = s.split("\t", limit = 2)
                        val body = (if (parts.size == 2) parts[1] else parts[0])
                            .replace("\\n", "\n")
                            .trim()
                        if (body.isNotEmpty()) remoteLines.add(body)
                    }
                }
            }

            val localPinned = ClipboardManager.getAllPinned()
                .map { it.text.trim() }
                .filter { it.isNotEmpty() }
            val localSet = localPinned.toSet()

            // Import remote snippets not yet pinned on OPPO
            for (snip in remoteLines) {
                if (snip !in localSet) {
                    ClipboardManager.insertPinned(snip)
                    pulledCount++
                }
            }

            // Export any locally pinned OPPO snippets missing from remote back to NAS
            val union = linkedSetOf<String>()
            union.addAll(remoteLines)
            var hasLocalNew = false
            for (snip in localPinned) {
                if (union.add(snip)) {
                    hasLocalNew = true
                }
            }

            if (hasLocalNew || (remoteMtime == null && union.isNotEmpty())) {
                localCacheFile.parentFile?.mkdirs()
                val header = "# 三端共享常用短语（Mac quickphrase <-> OPPO 剪贴板置顶 📌）\n"
                val content = buildString {
                    append(header)
                    var idx = 1
                    for (item in union) {
                        val escaped = item.replace("\r\n", "\n").replace("\n", "\\n")
                        append("s").append(idx++).append('\t').append(escaped).append('\n')
                    }
                }
                localCacheFile.writeText(content, Charsets.UTF_8)
                mkcolPath(baseUrl, "shared", authHeader)
                if (uploadFile(baseUrl, relPath, localCacheFile, authHeader)) {
                    pushedCount = 1
                }
            }
            pulledCount to pushedCount
        } catch (e: Exception) {
            Timber.w(e, "NasRimeSync: snippet sync failed")
            0 to 0
        }
    }

    private suspend fun triggerLocalRimeSync(fcitx: FcitxConnection): Boolean {
        return activateRimeAction(fcitx, "fcitx-rime-sync")
    }

    suspend fun deployIfCustomYamlNewer(context: Context, fcitx: FcitxConnection) {
        val ext = context.getExternalFilesDir(null) ?: return
        val rimeDir = File(ext, "data/rime")
        val customYaml = File(rimeDir, "double_pinyin_flypy.custom.yaml")
        val builtSchema = File(rimeDir, "build/double_pinyin_flypy.schema.yaml")
        if (customYaml.isFile && (!builtSchema.isFile || customYaml.lastModified() > builtSchema.lastModified())) {
            triggerLocalRimeDeploy(fcitx)
        }
    }

    private suspend fun triggerLocalRimeDeploy(fcitx: FcitxConnection): Boolean {
        return activateRimeAction(fcitx, "fcitx-rime-deploy")
    }

    private suspend fun activateRimeAction(fcitx: FcitxConnection, actionName: String): Boolean {
        return try {
            fcitx.runOnReady {
                val act = findActionByName(statusAreaActionsCached, actionName)
                if (act != null) {
                    activateAction(act.id)
                    true
                } else {
                    false
                }
            }
        } catch (e: Exception) {
            Timber.w(e, "NasRimeSync: Rime action $actionName unavailable")
            false
        }
    }

    private fun findActionByName(actions: Array<Action>?, target: String): Action? {
        if (actions == null) return null
        for (a in actions) {
            if (a.name == target) return a
            val nested = findActionByName(a.menu, target)
            if (nested != null) return nested
        }
        return null
    }

    private fun isTcpReachable(host: String, port: Int, timeoutMs: Int): Boolean {
        return try {
            Socket().use { s ->
                s.connect(InetSocketAddress(host, port), timeoutMs)
                true
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun encodeRel(rel: String): String =
        rel.trim('/').split('/').filter { it.isNotEmpty() }.joinToString("/") {
            URLEncoder.encode(it, "UTF-8").replace("+", "%20")
        }

    private fun buildUrl(baseUrl: String, rel: String): String {
        val enc = encodeRel(rel)
        return if (enc.isEmpty()) baseUrl else "$baseUrl/$enc"
    }

    // Raw HTTP/1.1 + HTTPS (TLS+SNI) request for WebDAV methods (PROPFIND / MKCOL) unsupported by HttpURLConnection
    private fun rawWebDavRequest(
        method: String,
        fullUrl: String,
        authHeader: String,
        extraHeaders: Map<String, String> = emptyMap()
    ): Pair<Int, String> {
        val uri = URI(fullUrl)
        val isHttps = uri.scheme.equals("https", ignoreCase = true)
        val host = uri.host
        val port = when {
            uri.port > 0 -> uri.port
            isHttps -> 443
            else -> 80
        }
        val hostHeader = if ((isHttps && port == 443) || (!isHttps && port == 80)) host else "$host:$port"
        val path = uri.rawPath.ifEmpty { "/" }

        val plainSock = Socket()
        plainSock.soTimeout = 15000
        plainSock.connect(InetSocketAddress(host, port), 5000)
        val sock: Socket = if (isHttps) {
            val sslFactory = SSLSocketFactory.getDefault() as SSLSocketFactory
            (sslFactory.createSocket(plainSock, host, port, true) as SSLSocket).apply {
                soTimeout = 15000
                startHandshake()
            }
        } else {
            plainSock
        }
        sock.use { s ->
            val req = buildString {
                append("$method $path HTTP/1.1\r\n")
                append("Host: $hostHeader\r\n")
                append("Authorization: $authHeader\r\n")
                append("Connection: close\r\n")
                append("Content-Length: 0\r\n")
                extraHeaders.forEach { (k, v) -> append("$k: $v\r\n") }
                append("\r\n")
            }
            s.getOutputStream().write(req.toByteArray(Charsets.UTF_8))
            s.getOutputStream().flush()

            val bis = BufferedInputStream(s.getInputStream())
            val raw = bis.readBytes()
            val sep = findHeaderEnd(raw)
            if (sep < 0) return -1 to ""
            val headerStr = String(raw, 0, sep, Charsets.ISO_8859_1)
            val statusLine = headerStr.lineSequence().firstOrNull().orEmpty()
            val code = statusLine.split(' ').getOrNull(1)?.toIntOrNull() ?: -1
            val isChunked = headerStr.lineSequence().any {
                it.startsWith("Transfer-Encoding:", ignoreCase = true) && it.contains("chunked", ignoreCase = true)
            }
            val bodyBytes = raw.copyOfRange(sep + 4, raw.size)
            val decoded = if (isChunked) dechunk(bodyBytes) else bodyBytes
            return code to String(decoded, Charsets.UTF_8)
        }
    }

    private fun findHeaderEnd(data: ByteArray): Int {
        for (i in 0..data.size - 4) {
            if (data[i] == 13.toByte() && data[i + 1] == 10.toByte() &&
                data[i + 2] == 13.toByte() && data[i + 3] == 10.toByte()
            ) return i
        }
        return -1
    }

    private fun dechunk(data: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        var idx = 0
        while (idx < data.size) {
            var lineEnd = idx
            while (lineEnd < data.size - 1 && !(data[lineEnd] == 13.toByte() && data[lineEnd + 1] == 10.toByte())) {
                lineEnd++
            }
            val sizeStr = String(data, idx, lineEnd - idx, Charsets.ISO_8859_1).trim().substringBefore(';')
            val chunkLen = sizeStr.toIntOrNull(16) ?: break
            idx = lineEnd + 2
            if (chunkLen == 0) break
            val end = minOf(idx + chunkLen, data.size)
            out.write(data, idx, end - idx)
            idx = end + 2
        }
        return out.toByteArray()
    }

    private fun mkcolPath(baseUrl: String, relDir: String, authHeader: String) {
        val parts = relDir.trim('/').split('/').filter { it.isNotEmpty() }
        var acc = ""
        for (p in parts) {
            acc = if (acc.isEmpty()) p else "$acc/$p"
            try {
                rawWebDavRequest("MKCOL", buildUrl(baseUrl, acc) + "/", authHeader)
            } catch (_: Exception) {
            }
        }
    }

    private fun propfind(baseUrl: String, relDir: String, authHeader: String): List<DavItem> {
        val targetUrl = buildUrl(baseUrl, relDir) + "/"
        val (code, body) = try {
            rawWebDavRequest("PROPFIND", targetUrl, authHeader, mapOf("Depth" to "1"))
        } catch (e: Exception) {
            Timber.w(e, "NasRimeSync: PROPFIND failed for $relDir")
            return emptyList()
        }
        if (code !in 200..299 || body.isBlank()) return emptyList()

        val basePath = URI(targetUrl).path.trimEnd('/')
        val results = mutableListOf<DavItem>()
        try {
            val parser = Xml.newPullParser()
            parser.setFeature(XmlPullParser.FEATURE_PROCESS_NAMESPACES, true)
            parser.setInput(StringReader(body))
            var inResponse = false
            var href: String? = null
            var isDir = false
            var lastModMs = 0L
            var curTag = ""
            var event = parser.eventType
            while (event != XmlPullParser.END_DOCUMENT) {
                when (event) {
                    XmlPullParser.START_TAG -> {
                        curTag = parser.name.lowercase(Locale.US)
                        when (curTag) {
                            "response" -> {
                                inResponse = true
                                href = null
                                isDir = false
                                lastModMs = 0L
                            }
                            "collection" -> if (inResponse) isDir = true
                        }
                    }
                    XmlPullParser.TEXT -> {
                        if (inResponse) {
                            val txt = parser.text?.trim().orEmpty()
                            if (txt.isNotEmpty()) {
                                when (curTag) {
                                    "href" -> href = txt
                                    "getlastmodified" -> lastModMs = parseHttpDate(txt)
                                }
                            }
                        }
                    }
                    XmlPullParser.END_TAG -> {
                        val endName = parser.name.lowercase(Locale.US)
                        if (endName == "response" && inResponse) {
                            val rawHref = href
                            if (!rawHref.isNullOrEmpty()) {
                                val decoded = URLDecoder.decode(rawHref, "UTF-8").trimEnd('/')
                                if (decoded != basePath) {
                                    val name = decoded.substringAfterLast('/')
                                    if (name.isNotEmpty()) {
                                        results.add(DavItem(name, isDir, lastModMs))
                                    }
                                }
                            }
                            inResponse = false
                        }
                        curTag = ""
                    }
                }
                event = parser.next()
            }
        } catch (e: Exception) {
            Timber.w(e, "NasRimeSync: XML parse error for $relDir")
        }
        return results
    }

    private fun parseHttpDate(s: String): Long {
        val fmts = arrayOf(
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEE, dd-MMM-yy HH:mm:ss zzz",
            "yyyy-MM-dd'T'HH:mm:ss'Z'"
        )
        for (pattern in fmts) {
            try {
                val sdf = SimpleDateFormat(pattern, Locale.US).apply {
                    timeZone = TimeZone.getTimeZone("GMT")
                }
                val d = sdf.parse(s)
                if (d != null) return d.time
            } catch (_: Exception) {
            }
        }
        return 0L
    }

    private fun remoteMtime(baseUrl: String, relPath: String, authHeader: String): Long? {
        val conn = (URL(buildUrl(baseUrl, relPath)).openConnection(Proxy.NO_PROXY) as HttpURLConnection)
        return try {
            conn.requestMethod = "HEAD"
            conn.connectTimeout = 5000
            conn.readTimeout = 10000
            conn.setRequestProperty("Authorization", authHeader)
            val code = conn.responseCode
            if (code in 200..299) {
                val lm = conn.lastModified
                if (lm > 0L) lm else 1L
            } else {
                null
            }
        } catch (_: Exception) {
            null
        } finally {
            conn.disconnect()
        }
    }

    private fun downloadFile(
        baseUrl: String,
        relPath: String,
        dst: File,
        authHeader: String,
        remoteMs: Long
    ): Boolean {
        val conn = (URL(buildUrl(baseUrl, relPath)).openConnection(Proxy.NO_PROXY) as HttpURLConnection)
        return try {
            conn.requestMethod = "GET"
            conn.connectTimeout = 5000
            conn.readTimeout = 20000
            conn.setRequestProperty("Authorization", authHeader)
            if (conn.responseCode !in 200..299) return false
            dst.parentFile?.mkdirs()
            val tmp = File(dst.parentFile, "${dst.name}.tmp")
            conn.inputStream.use { input ->
                tmp.outputStream().use { output -> input.copyTo(output) }
            }
            if (dst.exists()) dst.delete()
            tmp.renameTo(dst)
            val ts = if (remoteMs > 0L) remoteMs else conn.lastModified
            if (ts > 0L) dst.setLastModified(ts)
            true
        } catch (e: Exception) {
            Timber.w(e, "NasRimeSync: download failed for $relPath")
            false
        } finally {
            conn.disconnect()
        }
    }

    private fun uploadFile(baseUrl: String, relPath: String, src: File, authHeader: String): Boolean {
        val parent = relPath.substringBeforeLast('/', "")
        if (parent.isNotEmpty()) {
            mkcolPath(baseUrl, parent, authHeader)
        }
        val conn = (URL(buildUrl(baseUrl, relPath)).openConnection(Proxy.NO_PROXY) as HttpURLConnection)
        return try {
            conn.requestMethod = "PUT"
            conn.doOutput = true
            conn.connectTimeout = 5000
            conn.readTimeout = 20000
            conn.setRequestProperty("Authorization", authHeader)
            conn.setFixedLengthStreamingMode(src.length())
            src.inputStream().use { input ->
                conn.outputStream.use { output -> input.copyTo(output) }
            }
            conn.responseCode in 200..299
        } catch (e: Exception) {
            Timber.w(e, "NasRimeSync: upload failed for $relPath")
            false
        } finally {
            conn.disconnect()
        }
    }

    // Returns +1 if pulled, -1 if pushed, 0 if unchanged
    private fun syncBidirectional(baseUrl: String, localFile: File, relPath: String, authHeader: String): Int {
        val rm = remoteMtime(baseUrl, relPath, authHeader)
        val lm = if (localFile.isFile) localFile.lastModified() else null
        return when {
            rm != null && (lm == null || rm > lm + 2000L) ->
                if (downloadFile(baseUrl, relPath, localFile, authHeader, rm)) 1 else 0
            lm != null && (rm == null || lm > rm + 2000L) ->
                if (uploadFile(baseUrl, relPath, localFile, authHeader)) -1 else 0
            else -> 0
        }
    }
}
