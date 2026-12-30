/*
 * Cross-device Cloud Clipboard Manager v2 (Text + Image) over WebDAV.
 * - Optional LAN-first auto-probe (configured via `lanUrl` in config/nas-webdav.properties)
 *   with automatic WAN HTTPS fallback
 * - inline_text fast-path in latest.json (1 GET total for text <= 8KB)
 * - Immediate latest.json publish + async history.json maintenance
 * - recentShas echo-loop guard + live polling while IME window is open
 */
package org.fcitx.fcitx5.android.data.sync

import android.content.ClipData
import android.content.ClipDescription
import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.util.Base64
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import timber.log.Timber
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.Socket
import java.net.URI
import java.net.URL
import java.security.MessageDigest
import java.util.Collections
import java.util.LinkedHashSet
import java.util.Properties
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

object CloudClipboardManager {

    private const val PREF_NAME = "cloud_clipboard_sync"
    private const val KEY_LAST_SHA = "last_sha"
    private const val KEY_LAST_ETAG = "last_etag"
    private const val MIN_SYNC_INTERVAL_MS = 1500L
    private const val MAX_HISTORY = 15
    private const val INLINE_TEXT_MAX_BYTES = 8192

    private val busy = AtomicBoolean(false)
    private val histExecutor = Executors.newSingleThreadExecutor()
    private val recentShas: MutableSet<String> = Collections.synchronizedSet(LinkedHashSet())

    @Volatile
    private var lastAttemptMs = 0L
    @Volatile
    private var lanReachableCache: Boolean? = null
    @Volatile
    private var lanProbeTs = 0L

    private data class DavConfig(
        val baseUrl: String,
        val isLan: Boolean,
        val authHeader: String,
        val deviceId: String
    )

    data class CloudClipItem(
        val id: String,
        val device: String,
        val type: String,
        val ts: Long,
        val sha256: String,
        val file: String,
        val preview: String,
        val size: Int,
        val inlineText: String? = null
    ) {
        fun deviceLabel(): String = device.ifEmpty { "Peer" }
    }

    data class SyncEvent(
        val item: CloudClipItem,
        val text: String? = null,
        val imageUri: Uri? = null
    )

    private fun rememberSha(sha: String) {
        if (sha.isEmpty()) return
        synchronized(recentShas) {
            recentShas.remove(sha)
            recentShas.add(sha)
            while (recentShas.size > 32) {
                val it = recentShas.iterator()
                if (it.hasNext()) {
                    it.next()
                    it.remove()
                } else break
            }
        }
    }

    private fun isKnownSha(sha: String, persistedSha: String): Boolean {
        if (sha.isEmpty()) return false
        return sha == persistedSha || synchronized(recentShas) { recentShas.contains(sha) }
    }

    private fun isLanReachable(lanUrl: String): Boolean {
        if (lanUrl.isEmpty()) return false
        val now = System.currentTimeMillis()
        val cached = lanReachableCache
        if (cached != null && now - lanProbeTs < 60_000L) return cached
        val ok = try {
            val uri = URI(lanUrl)
            val host = uri.host ?: return false
            val port = if (uri.port > 0) uri.port else if (uri.scheme.equals("https", true)) 443 else 80
            Socket().use { s ->
                s.connect(InetSocketAddress(host, port), 280)
            }
            true
        } catch (_: Exception) {
            false
        }
        lanReachableCache = ok
        lanProbeTs = now
        return ok
    }

    private fun loadConfig(context: Context): DavConfig? {
        val ext = context.getExternalFilesDir(null) ?: return null
        val file = File(ext, "config/nas-webdav.properties")
        if (!file.isFile) return null
        return try {
            val props = Properties()
            file.inputStream().use { props.load(it) }
            val wanUrl = props.getProperty("url")?.trim()?.trimEnd('/') ?: return null
            val lanUrl = props.getProperty("lanUrl")?.trim()?.trimEnd('/').orEmpty()
            val user = props.getProperty("username")?.trim() ?: return null
            val pass = props.getProperty("password") ?: return null
            val dev = props.getProperty("deviceId")?.trim().orEmpty().ifEmpty { "android" }
            if (wanUrl.isEmpty() || user.isEmpty() || pass.isEmpty()) null
            else {
                val auth = "Basic " + Base64.encodeToString("$user:$pass".toByteArray(Charsets.UTF_8), Base64.NO_WRAP)
                val useLan = lanUrl.isNotEmpty() && isLanReachable(lanUrl)
                val base = if (useLan) "$lanUrl/clipboard" else "$wanUrl/clipboard"
                DavConfig(base, useLan, auth, dev)
            }
        } catch (e: Exception) {
            Timber.w(e, "CloudClip: loadConfig failed")
            null
        }
    }

    private fun sha256Hex(bytes: ByteArray): String {
        val md = MessageDigest.getInstance("SHA-256")
        return md.digest(bytes).joinToString("") { "%02x".format(it) }
    }

    private fun davRequest(
        cfg: DavConfig,
        method: String,
        rel: String,
        body: ByteArray? = null,
        extraHeaders: Map<String, String> = emptyMap(),
        timeoutMs: Int = 10000
    ): Triple<Int, Map<String, String>, ByteArray> {
        val url = cfg.baseUrl + (if (rel.isNotEmpty()) "/" + rel.trimStart('/') else "/")
        val conn = (URL(url).openConnection(Proxy.NO_PROXY) as HttpURLConnection)
        return try {
            conn.requestMethod = method
            conn.connectTimeout = 4000
            conn.readTimeout = timeoutMs
            conn.setRequestProperty("Authorization", cfg.authHeader)
            conn.setRequestProperty("Connection", "keep-alive")
            extraHeaders.forEach { (k, v) -> conn.setRequestProperty(k, v) }
            if (body != null) {
                conn.doOutput = true
                conn.setFixedLengthStreamingMode(body.size)
                conn.outputStream.use { it.write(body) }
            }
            val code = conn.responseCode
            val headers = buildMap {
                conn.headerFields.forEach { (k, v) ->
                    if (k != null && !v.isNullOrEmpty()) put(k.lowercase(), v.first())
                }
            }
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val data = stream?.use { it.readBytes() } ?: ByteArray(0)
            Triple(code, headers, data)
        } catch (e: Exception) {
            if (cfg.isLan) {
                lanReachableCache = false
                lanProbeTs = System.currentTimeMillis()
            }
            Timber.w(e, "CloudClip: %s %s failed", method, rel)
            Triple(-1, emptyMap(), ByteArray(0))
        }
    }

    private fun ensureDirs(cfg: DavConfig) {
        davRequest(cfg, "MKCOL", "", timeoutMs = 4000)
        davRequest(cfg, "MKCOL", "items/", timeoutMs = 4000)
    }

    private fun parseItem(o: JSONObject): CloudClipItem? {
        val id = o.optString("id", "")
        val file = o.optString("file", "")
        if (id.isEmpty() || file.isEmpty()) return null
        val inline = o.optString("inline_text", "").ifEmpty { null }
        return CloudClipItem(
            id = id,
            device = o.optString("device", ""),
            type = o.optString("type", "text"),
            ts = o.optLong("ts", 0L),
            sha256 = o.optString("sha256", ""),
            file = file,
            preview = o.optString("preview", ""),
            size = o.optInt("size", 0),
            inlineText = inline
        )
    }

    private fun loadHistoryRaw(cfg: DavConfig): MutableList<JSONObject> {
        val (code, _, data) = davRequest(cfg, "GET", "history.json", timeoutMs = 8000)
        if (code != 200 || data.isEmpty()) return mutableListOf()
        return try {
            val arr = JSONArray(String(data, Charsets.UTF_8))
            MutableList(arr.length()) { arr.getJSONObject(it) }
        } catch (_: Exception) {
            mutableListOf()
        }
    }

    private fun pushBytes(
        context: Context,
        cfg: DavConfig,
        type: String,
        raw: ByteArray,
        mime: String,
        ext: String,
        preview: String,
        inlineText: String? = null
    ): CloudClipItem? {
        ensureDirs(cfg)
        val sha = sha256Hex(raw)
        val ts = System.currentTimeMillis()
        val id = "$ts-${cfg.deviceId}-${sha.take(8)}"
        val rel = "items/$id.$ext"
        val (code, _, _) = davRequest(cfg, "PUT", rel, raw, mapOf("Content-Type" to mime), timeoutMs = 20000)
        if (code !in 200..299) return null

        val meta = JSONObject().apply {
            put("id", id)
            put("device", cfg.deviceId)
            put("type", type)
            put("ts", ts)
            put("mime", mime)
            put("sha256", sha)
            put("file", rel)
            put("preview", preview)
            put("size", raw.size)
        }
        val latest = JSONObject(meta.toString()).apply {
            if (inlineText != null && raw.size <= INLINE_TEXT_MAX_BYTES) {
                put("inline_text", inlineText)
            }
        }
        // Publish latest.json immediately for sub-second delivery to peer devices
        davRequest(cfg, "PUT", "latest.json", latest.toString().toByteArray(Charsets.UTF_8), mapOf("Content-Type" to "application/json"))

        rememberSha(sha)
        context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_LAST_SHA, sha)
            .apply()

        // Update history.json & prune evicted items asynchronously
        histExecutor.execute {
            runCatching {
                val hist = loadHistoryRaw(cfg).filter { it.optString("sha256") != sha }.toMutableList()
                hist.add(0, meta)
                val evicted = if (hist.size > MAX_HISTORY) hist.subList(MAX_HISTORY, hist.size).toList() else emptyList()
                val kept = hist.take(MAX_HISTORY)
                val histArr = JSONArray().apply { kept.forEach { put(it) } }
                davRequest(cfg, "PUT", "history.json", histArr.toString().toByteArray(Charsets.UTF_8), mapOf("Content-Type" to "application/json"))
                evicted.forEach { old ->
                    val oldFile = old.optString("file")
                    if (oldFile.startsWith("items/")) {
                        davRequest(cfg, "DELETE", oldFile, timeoutMs = 5000)
                    }
                }
            }
        }
        return parseItem(latest)
    }

    private fun savePngToGalleryAndClipboard(context: Context, id: String, pngBytes: ByteArray): Uri? {
        return try {
            val resolver = context.contentResolver
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, "$id.png")
                put(MediaStore.Images.Media.MIME_TYPE, "image/png")
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/Fcitx5Sync")
                    put(MediaStore.Images.Media.IS_PENDING, 1)
                }
            }
            val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: return null
            resolver.openOutputStream(uri)?.use { it.write(pngBytes) }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                values.clear()
                values.put(MediaStore.Images.Media.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
            }
            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? android.content.ClipboardManager
            cm?.setPrimaryClip(ClipData.newUri(resolver, "CloudImage", uri))
            uri
        } catch (e: Exception) {
            Timber.w(e, "CloudClip: savePngToGalleryAndClipboard failed")
            null
        }
    }

    private fun readLocalPlainClipboard(context: Context): String? {
        return try {
            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? android.content.ClipboardManager ?: return null
            val clip = cm.primaryClip ?: return null
            if (clip.itemCount <= 0) return null
            val desc = clip.description
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                if (desc.extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false) == true) return null
            } else if (desc.extras?.getBoolean("android.content.extra.IS_SENSITIVE", false) == true) {
                return null
            }
            val txt = clip.getItemAt(0).coerceToText(context)?.toString()?.trim()
            if (txt.isNullOrEmpty() || txt.toByteArray(Charsets.UTF_8).size > 250_000) null else txt
        } catch (_: Exception) {
            null
        }
    }

    suspend fun syncOnKeyboardOpen(context: Context, force: Boolean = false): SyncEvent? {
        val now = System.currentTimeMillis()
        if (!force && now - lastAttemptMs < MIN_SYNC_INTERVAL_MS) return null
        if (!busy.compareAndSet(false, true)) return null
        lastAttemptMs = now
        return try {
            withContext(Dispatchers.IO) {
                val cfg = loadConfig(context) ?: return@withContext null
                val prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
                var lastSha = prefs.getString(KEY_LAST_SHA, "") ?: ""
                val lastEtag = if (force) "" else (prefs.getString(KEY_LAST_ETAG, "") ?: "")

                // 1. Check if user copied new local text on phone -> push to cloud for peer devices
                val localText = readLocalPlainClipboard(context)
                if (localText != null) {
                    val raw = localText.toByteArray(Charsets.UTF_8)
                    val localSha = sha256Hex(raw)
                    if (!isKnownSha(localSha, lastSha)) {
                        val oneLine = localText.replace(Regex("\\s+"), " ").trim()
                        val prev = if (oneLine.length > 50) oneLine.take(50) + "…" else oneLine
                        val pushed = pushBytes(
                            context, cfg, "text", raw, "text/plain; charset=utf-8", "txt", prev, inlineText = localText
                        )
                        if (pushed != null) {
                            lastSha = localSha
                            Timber.i("CloudClip: pushed local text (%d bytes)", raw.size)
                        }
                    }
                }

                // 2. Poll cloud latest.json (ETag 304 -> ~0 bytes; inline_text -> 1 GET total)
                val hdrs = if (lastEtag.isNotEmpty()) mapOf("If-None-Match" to lastEtag) else emptyMap()
                val (code, rh, body) = davRequest(cfg, "GET", "latest.json", extraHeaders = hdrs, timeoutMs = 6000)
                if (code == 304 || code != 200 || body.isEmpty()) return@withContext null
                val newEtag = rh["etag"].orEmpty()
                if (newEtag.isNotEmpty()) {
                    prefs.edit().putString(KEY_LAST_ETAG, newEtag).apply()
                }
                val item = parseItem(JSONObject(String(body, Charsets.UTF_8))) ?: return@withContext null
                if (!force && (item.device == cfg.deviceId || isKnownSha(item.sha256, lastSha))) {
                    return@withContext null
                }
                fetchAndApplyItemInternal(context, cfg, item)
            }
        } catch (e: Exception) {
            Timber.w(e, "CloudClip: syncOnKeyboardOpen failed")
            null
        } finally {
            busy.set(false)
        }
    }

    private fun fetchAndApplyItemInternal(context: Context, cfg: DavConfig, item: CloudClipItem): SyncEvent? {
        val prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
        // Fast-path: inline_text embedded directly in latest.json (zero extra roundtrip)
        if (item.type == "text" && !item.inlineText.isNullOrEmpty()) {
            val text = item.inlineText
            val sha = item.sha256.ifEmpty { sha256Hex(text.toByteArray(Charsets.UTF_8)) }
            rememberSha(sha)
            rememberSha(sha256Hex(text.trim().toByteArray(Charsets.UTF_8)))
            prefs.edit().putString(KEY_LAST_SHA, sha).apply()
            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? android.content.ClipboardManager
            cm?.setPrimaryClip(ClipData.newPlainText("CloudText", text))
            return SyncEvent(item = item, text = text, imageUri = null)
        }

        if (!item.file.startsWith("items/") || item.file.contains("..")) return null
        val (code, _, raw) = davRequest(cfg, "GET", item.file, timeoutMs = 20000)
        if (code != 200 || raw.isEmpty()) return null
        val sha = item.sha256.ifEmpty { sha256Hex(raw) }
        rememberSha(sha)
        prefs.edit().putString(KEY_LAST_SHA, sha).apply()

        return if (item.type == "image") {
            val uri = savePngToGalleryAndClipboard(context, item.id, raw)
            SyncEvent(item = item, text = null, imageUri = uri)
        } else {
            val text = String(raw, Charsets.UTF_8)
            rememberSha(sha256Hex(text.trim().toByteArray(Charsets.UTF_8)))
            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? android.content.ClipboardManager
            cm?.setPrimaryClip(ClipData.newPlainText("CloudText", text))
            SyncEvent(item = item, text = text, imageUri = null)
        }
    }

    suspend fun fetchHistory(context: Context): List<CloudClipItem> = withContext(Dispatchers.IO) {
        val cfg = loadConfig(context) ?: return@withContext emptyList()
        loadHistoryRaw(cfg).mapNotNull { parseItem(it) }
    }

    suspend fun fetchAndApplyItem(context: Context, item: CloudClipItem): SyncEvent? = withContext(Dispatchers.IO) {
        val cfg = loadConfig(context) ?: return@withContext null
        fetchAndApplyItemInternal(context, cfg, item)
    }

    suspend fun uploadLatestGalleryImage(context: Context): Result<String> = withContext(Dispatchers.IO) {
        runCatching {
            val cfg = loadConfig(context) ?: error("未配置 WebDAV 同步文件")
            val resolver = context.contentResolver
            val projection = arrayOf(
                MediaStore.Images.Media._ID,
                MediaStore.Images.Media.DISPLAY_NAME,
                MediaStore.Images.Media.DATE_ADDED
            )
            val cursor = resolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                projection,
                null,
                null,
                "${MediaStore.Images.Media.DATE_ADDED} DESC"
            ) ?: error("无法读取相册（请授予照片读取权限）")

            var targetUri: Uri? = null
            var displayName = "screenshot"
            cursor.use { c ->
                if (c.moveToFirst()) {
                    val id = c.getLong(c.getColumnIndexOrThrow(MediaStore.Images.Media._ID))
                    displayName = c.getString(c.getColumnIndexOrThrow(MediaStore.Images.Media.DISPLAY_NAME)) ?: "image"
                    targetUri = Uri.withAppendedPath(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id.toString())
                }
            }
            val uri = targetUri ?: error("相册暂无图片")
            val rawInput = resolver.openInputStream(uri)?.use { it.readBytes() } ?: error("读取图片失败")
            val bmp = BitmapFactory.decodeByteArray(rawInput, 0, rawInput.size) ?: error("图片解码失败")
            val maxSide = 1920f
            val scale = min(1f, maxSide / max(bmp.width, bmp.height).toFloat())
            val outBmp = if (scale < 0.99f) {
                Bitmap.createScaledBitmap(
                    bmp,
                    max(1, (bmp.width * scale).roundToInt()),
                    max(1, (bmp.height * scale).roundToInt()),
                    true
                )
            } else bmp
            val outW = outBmp.width
            val outH = outBmp.height
            val baos = ByteArrayOutputStream()
            outBmp.compress(Bitmap.CompressFormat.PNG, 92, baos)
            val pngBytes = baos.toByteArray()
            if (outBmp !== bmp) outBmp.recycle()
            bmp.recycle()
            require(pngBytes.size <= 8 * 1024 * 1024) { "图片过大(>8MB)" }
            val preview = "图片 ${outW}×${outH} (${pngBytes.size / 1024} KB)"
            val pushed = pushBytes(context, cfg, "image", pngBytes, "image/png", "png", preview)
                ?: error("上传 WebDAV 失败")
            "已传「$displayName」(${pushed.size / 1024} KB) 到云剪贴板"
        }
    }
}
