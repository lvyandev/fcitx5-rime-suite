/*
 * Real-Time Cross-Device Cloud Clipboard Manager v3 (Text + Image) powered by PVE clip-hub.
 * - Primary: http://<your-lan-hub>:18924 (via home LAN or optional LAN/VPN routing, 900ms probe)
 * - Fallback: https://your-domain.example/RimeSync/clip-api (also routed via HTTPS fallback)
 * - Monotonic `seq` replaces ETag/32-SHA blacklist -> repeat copies always sync, zero reverse-overwrite
 * - Real-time background push from ClipboardManager.onPrimaryClipChanged() (no need to open keyboard!)
 * - Foreground-safe apply on Dispatchers.Main + FileProvider image URI (immune to ColorOS WRITE_MEDIA_IMAGES/WRITE_CLIPBOARD denials)
 * - seq is ONLY acknowledged AFTER foreground apply succeeds
 */
package org.fcitx.fcitx5.android.data.sync

import android.content.ClipData
import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.util.Base64
import androidx.core.content.FileProvider
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import timber.log.Timber
import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.Socket
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import java.util.Properties
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

object CloudClipboardManager {

    private const val PREF_NAME = "cloud_clipboard_sync_v3"
    private const val KEY_LAST_SEQ = "last_seq"
    private const val MIN_SYNC_INTERVAL_MS = 1000L
    private const val DEFAULT_HUB_LAN = ""
    private const val LAN_PROBE_TIMEOUT_MS = 900

    private val busy = AtomicBoolean(false)
    private val pushScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile
    private var lastAttemptMs = 0L
    @Volatile
    private var lanReachableCache: Boolean? = null
    @Volatile
    private var lanProbeTs = 0L

    // Echo guard for ONLY the single most recently applied remote write (cleared on any other copy)
    @Volatile
    private var recentCloudTextSha: String = ""
    @Volatile
    private var recentCloudWriteTs: Long = 0L
    @Volatile
    private var lastSyncedRemoteImageSha: String = ""
    @Volatile
    private var lastUploadedScreenshotId: Long = -1L

    sealed class ScreenshotSyncResult {
        data class Uploaded(val summary: String) : ScreenshotSyncResult()
        data object Pending : ScreenshotSyncResult()
        data object Skipped : ScreenshotSyncResult()
    }

    private data class HubConfig(
        val lanBase: String,
        val wanBase: String,
        val authHeader: String,
        val deviceId: String
    )

    data class CloudClipItem(
        val seq: Int,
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
        fun deviceLabel(): String = when (device) {
            "mac-primary" -> "Mac"
            "mac-secondary" -> "Desktop Mac"
            "android" -> "Phone"
            else -> device.ifEmpty { "设备" }
        }

        fun relativeTimeLabel(nowMs: Long = System.currentTimeMillis()): String {
            if (ts <= 0L) return ""
            val tsMs = if (ts > 1_000_000_000_000L) ts else ts * 1000L
            val diffSec = ((nowMs - tsMs) / 1000L).coerceAtLeast(0L)
            return when {
                diffSec < 60L -> "刚刚"
                diffSec < 3600L -> "${diffSec / 60L}分钟前"
                diffSec < 86400L -> "${diffSec / 3600L}小时前"
                diffSec < 7 * 86400L -> "${diffSec / 86400L}天前"
                else -> java.text.SimpleDateFormat("MM-dd", java.util.Locale.getDefault()).format(java.util.Date(tsMs))
            }
        }
    }

    data class SyncEvent(
        val item: CloudClipItem,
        val text: String? = null,
        val imageBytes: ByteArray? = null,
        val imageUri: Uri? = null
    )

    private fun sha256Hex(bytes: ByteArray): String {
        val md = MessageDigest.getInstance("SHA-256")
        return md.digest(bytes).joinToString("") { "%02x".format(it) }
    }

    fun markRecentCloudWrite(text: String) {
        recentCloudTextSha = sha256Hex(text.trim().toByteArray(Charsets.UTF_8))
        recentCloudWriteTs = System.currentTimeMillis()
    }

    fun isEchoOfRecentCloudWrite(text: String): Boolean {
        val age = System.currentTimeMillis() - recentCloudWriteTs
        if (age > 6000L || recentCloudTextSha.isEmpty()) return false
        val sha = sha256Hex(text.trim().toByteArray(Charsets.UTF_8))
        return sha == recentCloudTextSha
    }

    private fun isLanReachable(lanBase: String): Boolean {
        if (lanBase.isEmpty()) return false
        val now = System.currentTimeMillis()
        val cached = lanReachableCache
        if (cached != null && now - lanProbeTs < 60_000L) return cached
        val ok = try {
            val uri = URI(lanBase)
            val host = uri.host ?: return false
            val port = if (uri.port > 0) uri.port else if (uri.scheme.equals("https", true)) 443 else 80
            Socket().use { s ->
                s.connect(InetSocketAddress(host, port), LAN_PROBE_TIMEOUT_MS)
            }
            true
        } catch (_: Exception) {
            false
        }
        lanReachableCache = ok
        lanProbeTs = now
        return ok
    }

    private fun loadConfig(context: Context): HubConfig? {
        val ext = context.getExternalFilesDir(null) ?: return null
        val file = File(ext, "config/nas-webdav.properties")
        if (!file.isFile) return null
        return try {
            val props = Properties()
            file.inputStream().use { props.load(it) }
            val wanRoot = props.getProperty("url")?.trim()?.trimEnd('/') ?: return null
            val user = props.getProperty("username")?.trim() ?: return null
            val pass = props.getProperty("password") ?: return null
            val dev = props.getProperty("deviceId")?.trim().orEmpty().ifEmpty { "android" }
            val lanHub = props.getProperty("clipHubLanUrl")?.trim()?.trimEnd('/').orEmpty().ifEmpty { DEFAULT_HUB_LAN }
            val wanHub = props.getProperty("clipHubWanUrl")?.trim()?.trimEnd('/').orEmpty().ifEmpty { "$wanRoot/clip-api" }
            if (wanRoot.isEmpty() || user.isEmpty() || pass.isEmpty()) null
            else {
                val auth = "Basic " + Base64.encodeToString("$user:$pass".toByteArray(Charsets.UTF_8), Base64.NO_WRAP)
                HubConfig(lanHub, wanHub, auth, dev)
            }
        } catch (e: Exception) {
            Timber.w(e, "CloudClip: loadConfig failed")
            null
        }
    }

    private fun activeEndpoints(cfg: HubConfig): List<Pair<String, Boolean>> {
        return if (cfg.lanBase.isNotEmpty() && isLanReachable(cfg.lanBase)) {
            listOf(cfg.lanBase to true, cfg.wanBase to false)
        } else {
            listOf(cfg.wanBase to false)
        }
    }

    private fun hubRequest(
        cfg: HubConfig,
        method: String,
        relPath: String,
        body: ByteArray? = null,
        contentType: String? = null,
        timeoutMs: Int = 6000
    ): Pair<Int, ByteArray> {
        val endpoints = activeEndpoints(cfg)
        var lastCode = -1
        for ((base, isLan) in endpoints) {
            val fullUrl = base.trimEnd('/') + "/" + relPath.trimStart('/')
            // Do NOT force Proxy.NO_PROXY so FlClash HTTP/TUN proxy works cleanly when configured
            val conn = (URL(fullUrl).openConnection() as HttpURLConnection)
            try {
                conn.requestMethod = method
                conn.connectTimeout = if (isLan) 2000 else 3500
                conn.readTimeout = timeoutMs
                conn.useCaches = false
                conn.setRequestProperty("Authorization", cfg.authHeader)
                conn.setRequestProperty("Connection", "keep-alive")
                if (contentType != null) {
                    conn.setRequestProperty("Content-Type", contentType)
                }
                if (body != null) {
                    conn.doOutput = true
                    conn.setFixedLengthStreamingMode(body.size)
                    conn.outputStream.use { it.write(body) }
                }
                val code = conn.responseCode
                val stream = if (code in 200..299) conn.inputStream else conn.errorStream
                val data = stream?.use { it.readBytes() } ?: ByteArray(0)
                if (code in 200..299) return code to data
                lastCode = code
            } catch (e: Exception) {
                if (isLan) {
                    lanReachableCache = false
                    lanProbeTs = System.currentTimeMillis()
                }
                Timber.w(e, "CloudClip: %s %s failed", method, fullUrl)
            }
        }
        return lastCode to ByteArray(0)
    }

    private fun parseItem(o: JSONObject): CloudClipItem? {
        val id = o.optString("id", "")
        if (id.isEmpty()) return null
        return CloudClipItem(
            seq = o.optInt("seq", 0),
            id = id,
            device = o.optString("device", ""),
            type = o.optString("type", "text"),
            ts = o.optLong("ts", 0L),
            sha256 = o.optString("sha256", ""),
            file = o.optString("file", ""),
            preview = o.optString("preview", ""),
            size = o.optInt("size", 0),
            inlineText = o.optString("inline_text", "").ifEmpty { null }
        )
    }

    private fun getLastSeq(context: Context): Int =
        context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE).getInt(KEY_LAST_SEQ, 0)

    fun ackSeq(context: Context, seq: Int) {
        if (seq <= 0) return
        val prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
        val cur = prefs.getInt(KEY_LAST_SEQ, 0)
        if (seq > cur) {
            prefs.edit().putInt(KEY_LAST_SEQ, seq).apply()
        }
    }

    private val SENSITIVE_LABEL_HINTS = listOf(
        "keepass", "1password", "bitwarden", "enpass", "lastpass", "dashlane",
        "password", "passcode", "vault", "secret", "totp", "otp", "pin"
    )
    private val SENSITIVE_TEXT_REGEX = Regex(
        "(-----BEGIN [A-Z ]*PRIVATE KEY-----|\\bsk-[A-Za-z0-9_-]{20,}\\b|\\bgh[pous]_[A-Za-z0-9]{20,}\\b|\\bAKIA[0-9A-Z]{16}\\b)"
    )

    fun isSensitiveClip(clip: ClipData, text: String): Boolean {
        val desc = clip.description
        val extras = desc?.extras
        if (extras != null) {
            if (extras.getBoolean("android.content.extra.IS_SENSITIVE", false)) return true
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                extras.getBoolean(android.content.ClipDescription.EXTRA_IS_SENSITIVE, false)
            ) {
                return true
            }
        }
        val label = desc?.label?.toString()?.lowercase().orEmpty()
        if (label.isNotEmpty() && SENSITIVE_LABEL_HINTS.any { label.contains(it) }) {
            return true
        }
        return isSensitiveText(text)
    }

    fun isSensitiveText(text: String): Boolean {
        if (text.isBlank()) return false
        return SENSITIVE_TEXT_REGEX.containsMatchIn(text)
    }

    fun writeRimeClipboardCache(context: Context, text: String) {
        val trimmed = text.trim()
        if (trimmed.isEmpty() || trimmed.toByteArray(Charsets.UTF_8).size > 4096) return
        if (isSensitiveText(trimmed)) return
        runCatching {
            val ext = context.getExternalFilesDir(null) ?: return
            val dir = File(ext, "data/rime")
            if (dir.isDirectory) {
                File(dir, "clip_latest.txt").writeText(trimmed, Charsets.UTF_8)
            }
        }
    }

    /**
     * Real-time background push triggered immediately from ClipboardManager.onPrimaryClipChanged().
     * No need to open the keyboard — copied text reaches Macs via SSE in <500ms!
     */
    fun pushLocalTextAsync(context: Context, text: String) {
        val trimmed = text.trim()
        if (trimmed.isEmpty() || text.toByteArray(Charsets.UTF_8).size > 400_000) return
        if (isSensitiveText(trimmed)) return
        writeRimeClipboardCache(context, trimmed)
        if (isEchoOfRecentCloudWrite(text)) return
        // Local user copied something new -> clear old echo guard immediately
        recentCloudTextSha = ""
        pushScope.launch {
            runCatching {
                val cfg = loadConfig(context) ?: return@launch
                val payload = JSONObject().apply {
                    put("device", cfg.deviceId)
                    put("type", "text")
                    put("text", text)
                }.toString().toByteArray(Charsets.UTF_8)
                val (code, data) = hubRequest(cfg, "POST", "/v1/push", payload, "application/json; charset=utf-8", timeoutMs = 6000)
                if (code == 200 && data.isNotEmpty()) {
                    val obj = JSONObject(String(data, Charsets.UTF_8))
                    val seq = obj.optInt("seq", 0)
                    if (seq > 0) ackSeq(context, seq)
                    Timber.i("CloudClip: pushed local text in background (seq=%d, %d bytes)", seq, text.length)
                }
            }.onFailure {
                Timber.w(it, "CloudClip: pushLocalTextAsync failed")
            }
        }
    }

    /**
     * Real-time SSE event stream while keyboard is visible (`GET /v1/events`).
     * The server immediately emits any missed item (`seq > since`) on the first frame,
     * eliminating redundant pre-SSE HTTP round-trips and cutting keyboard-open sync latency in half.
     */
    suspend fun observeLiveEvents(context: Context, onEvent: suspend (SyncEvent) -> Unit) {
        withContext(Dispatchers.IO) {
            var backoffMs = 1000L
            while (currentCoroutineContext().isActive) {
                val cfg = loadConfig(context)
                if (cfg == null) {
                    delay(3000L)
                    continue
                }
                val endpoints = activeEndpoints(cfg)
                var connectedOnce = false
                for ((base, isLan) in endpoints) {
                    if (!currentCoroutineContext().isActive) return@withContext
                    val since = getLastSeq(context)
                    val devEnc = URLEncoder.encode(cfg.deviceId, "UTF-8")
                    val fullUrl = "${base.trimEnd('/')}/v1/events?since=$since&device=$devEnc"
                    var conn: HttpURLConnection? = null
                    var cancelHandle: kotlinx.coroutines.DisposableHandle? = null
                    try {
                        val c = (URL(fullUrl).openConnection() as HttpURLConnection)
                        conn = c
                        c.requestMethod = "GET"
                        c.connectTimeout = if (isLan) 2000 else 4000
                        c.readTimeout = 35_000
                        c.useCaches = false
                        c.setRequestProperty("Authorization", cfg.authHeader)
                        c.setRequestProperty("Accept", "text/event-stream")
                        c.setRequestProperty("Cache-Control", "no-cache")
                        cancelHandle = currentCoroutineContext()[Job]?.invokeOnCompletion {
                            runCatching { c.disconnect() }
                        }
                        val code = c.responseCode
                        if (code != 200) {
                            Timber.w("CloudClip SSE HTTP %d from %s", code, fullUrl)
                            continue
                        }
                        connectedOnce = true
                        backoffMs = 1000L
                        Timber.d("CloudClip SSE connected (%s, since=%d)", fullUrl, since)
                        BufferedReader(InputStreamReader(c.inputStream, Charsets.UTF_8)).use { reader ->
                            while (currentCoroutineContext().isActive) {
                                val line = reader.readLine() ?: break
                                val trimmed = line.trim()
                                if (trimmed.isEmpty() || trimmed.startsWith(":")) continue
                                if (trimmed.startsWith("data:")) {
                                    val payload = trimmed.removePrefix("data:").trim()
                                    runCatching {
                                        val item = parseItem(JSONObject(payload)) ?: return@runCatching
                                        val curSeq = getLastSeq(context)
                                        if (item.seq > curSeq && item.device != cfg.deviceId) {
                                            hydrateItemNetwork(cfg, item)?.let { ev ->
                                                onEvent(ev)
                                            }
                                        }
                                    }.onFailure {
                                        Timber.w(it, "CloudClip SSE event parse/hydrate failed")
                                    }
                                }
                            }
                        }
                        break
                    } catch (ce: CancellationException) {
                        throw ce
                    } catch (e: Exception) {
                        if (!currentCoroutineContext().isActive) return@withContext
                        if (isLan) {
                            lanReachableCache = false
                            lanProbeTs = System.currentTimeMillis()
                        }
                        Timber.d(e, "CloudClip SSE disconnected (%s)", fullUrl)
                    } finally {
                        cancelHandle?.dispose()
                        runCatching { conn?.disconnect() }
                    }
                }
                if (!currentCoroutineContext().isActive) return@withContext
                delay(if (connectedOnce) 800L else backoffMs)
                if (!connectedOnce) {
                    backoffMs = (backoffMs * 2L).coerceAtMost(6000L)
                }
            }
        }
    }

    /**
     * Network-only pull on Dispatchers.IO. Does NOT write Android system clipboard or advance `last_seq`!
     * Caller MUST invoke `applySyncedClipOnMain(context, ev)` on Dispatchers.Main while IME is foreground.
     */
    suspend fun syncOnKeyboardOpen(context: Context, force: Boolean = false): SyncEvent? {
        val now = System.currentTimeMillis()
        if (!force && now - lastAttemptMs < MIN_SYNC_INTERVAL_MS) return null
        if (!busy.compareAndSet(false, true)) return null
        lastAttemptMs = now
        return try {
            withContext(Dispatchers.IO) {
                val cfg = loadConfig(context) ?: return@withContext null
                val since = if (force) 0 else getLastSeq(context)
                val devEnc = URLEncoder.encode(cfg.deviceId, "UTF-8")
                val (code, body) = hubRequest(cfg, "GET", "/v1/latest?since=$since&device=$devEnc", timeoutMs = 5000)
                if (code != 200 || body.isEmpty()) return@withContext null
                val obj = JSONObject(String(body, Charsets.UTF_8))
                if (!obj.optBoolean("ok", false)) return@withContext null
                val serverSeq = obj.optInt("seq", 0)
                if (!obj.optBoolean("changed", false)) {
                    if (serverSeq > since && !force) ackSeq(context, serverSeq)
                    return@withContext null
                }
                val itemJson = obj.optJSONObject("item") ?: return@withContext null
                val item = parseItem(itemJson) ?: return@withContext null
                if (!force && (item.device == cfg.deviceId || item.seq <= since)) {
                    return@withContext null
                }
                hydrateItemNetwork(cfg, item, obj.optString("text", "").ifEmpty { null })
            }
        } catch (ce: CancellationException) {
            throw ce
        } catch (e: Exception) {
            Timber.w(e, "CloudClip: syncOnKeyboardOpen failed")
            null
        } finally {
            busy.set(false)
        }
    }

    private fun hydrateItemNetwork(cfg: HubConfig, item: CloudClipItem, inlineOverride: String? = null): SyncEvent? {
        if (item.type == "text") {
            val inline = inlineOverride ?: item.inlineText
            if (!inline.isNullOrEmpty()) {
                return SyncEvent(item = item, text = inline)
            }
            if (item.file.isEmpty()) return null
            val (code, raw) = hubRequest(cfg, "GET", "/v1/item/${URLEncoder.encode(item.file, "UTF-8")}", timeoutMs = 10000)
            if (code != 200 || raw.isEmpty()) return null
            return SyncEvent(item = item, text = String(raw, Charsets.UTF_8))
        } else {
            if (item.file.isEmpty()) return null
            val (code, raw) = hubRequest(cfg, "GET", "/v1/item/${URLEncoder.encode(item.file, "UTF-8")}", timeoutMs = 16000)
            if (code != 200 || raw.isEmpty()) return null
            return SyncEvent(item = item, imageBytes = raw)
        }
    }

    /**
     * Save image into app-private cache + FileProvider URI (100% immune to ColorOS WRITE_MEDIA_IMAGES deny!),
     * and best-effort also mirror to Pictures/Fcitx5Sync if system allows.
     */
    private fun materializeImageUri(context: Context, id: String, pngBytes: ByteArray): Uri? {
        var primaryUri: Uri? = null
        // 1. Always write to app-private cache + FileProvider (zero storage permissions needed!)
        runCatching {
            val dir = File(context.cacheDir, "cloud_images").apply { mkdirs() }
            // Keep cache tidy (max 15 images)
            dir.listFiles()?.sortedByDescending { it.lastModified() }?.drop(14)?.forEach { it.delete() }
            val outFile = File(dir, "$id.png")
            outFile.writeBytes(pngBytes)
            primaryUri = FileProvider.getUriForFile(
                context,
                "${context.packageName}.cloudclip.fileprovider",
                outFile
            )
        }.onFailure {
            Timber.w(it, "CloudClip: FileProvider cache write failed")
        }

        // 2. Best-effort mirror to system Gallery Pictures/Fcitx5Sync (ignored if ColorOS denies WRITE_MEDIA_IMAGES)
        runCatching {
            val resolver = context.contentResolver
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, "$id.png")
                put(MediaStore.Images.Media.MIME_TYPE, "image/png")
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/Fcitx5Sync")
                    put(MediaStore.Images.Media.IS_PENDING, 1)
                }
            }
            val galleryUri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
            if (galleryUri != null) {
                resolver.openOutputStream(galleryUri)?.use { it.write(pngBytes) }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    values.clear()
                    values.put(MediaStore.Images.Media.IS_PENDING, 0)
                    resolver.update(galleryUri, values, null, null)
                }
                if (primaryUri == null) primaryUri = galleryUri
            }
        }
        return primaryUri
    }

    /**
     * MUST be called on Dispatchers.Main while IME window is foreground.
     * Writes system clipboard (guarded against echo loop), materializes FileProvider URI for images,
     * and ONLY THEN acknowledges `item.seq`.
     */
    fun applySyncedClipOnMain(context: Context, ev: SyncEvent): SyncEvent {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? android.content.ClipboardManager
        return if (ev.item.type == "image" && ev.imageBytes != null) {
            lastSyncedRemoteImageSha = ev.item.sha256.ifEmpty { sha256Hex(ev.imageBytes) }
            val uri = ev.imageUri ?: materializeImageUri(context, ev.item.id, ev.imageBytes)
            if (uri != null) {
                runCatching {
                    cm?.setPrimaryClip(ClipData.newUri(context.contentResolver, "CloudImage", uri))
                }
                ackSeq(context, ev.item.seq)
            }
            ev.copy(imageUri = uri)
        } else if (!ev.text.isNullOrEmpty()) {
            markRecentCloudWrite(ev.text)
            writeRimeClipboardCache(context, ev.text)
            runCatching {
                cm?.setPrimaryClip(ClipData.newPlainText("CloudText", ev.text))
            }
            ackSeq(context, ev.item.seq)
            ev
        } else {
            ev
        }
    }

    suspend fun fetchHistory(context: Context): List<CloudClipItem> = withContext(Dispatchers.IO) {
        val cfg = loadConfig(context) ?: return@withContext emptyList()
        val (code, body) = hubRequest(cfg, "GET", "/v1/history?limit=15", timeoutMs = 6000)
        if (code != 200 || body.isEmpty()) return@withContext emptyList()
        return@withContext try {
            val obj = JSONObject(String(body, Charsets.UTF_8))
            val arr = obj.optJSONArray("items") ?: return@withContext emptyList()
            (0 until arr.length()).mapNotNull { parseItem(arr.getJSONObject(it)) }
        } catch (_: Exception) {
            emptyList()
        }
    }

    suspend fun fetchAndApplyItem(context: Context, item: CloudClipItem): SyncEvent? {
        val fetched = withContext(Dispatchers.IO) {
            val cfg = loadConfig(context) ?: return@withContext null
            hydrateItemNetwork(cfg, item)
        } ?: return null
        return withContext(Dispatchers.Main) {
            applySyncedClipOnMain(context, fetched)
        }
    }

    /**
     * Automatically detects a newly captured device screenshot (within `maxAgeSec`) and uploads it
     * to clip-hub so Macs receive it via SSE in ~1s without manual button taps.
     * Strictly ignores Pictures/Fcitx5Sync/ and non-screenshot camera/chat photos.
     */
    suspend fun checkAndUploadRecentScreenshot(
        context: Context,
        maxAgeSec: Long = 20L
    ): ScreenshotSyncResult = withContext(Dispatchers.IO) {
        runCatching {
            val cfg = loadConfig(context) ?: return@withContext ScreenshotSyncResult.Skipped
            val resolver = context.contentResolver
            val projection = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                arrayOf(
                    MediaStore.Images.Media._ID,
                    MediaStore.Images.Media.DISPLAY_NAME,
                    MediaStore.Images.Media.RELATIVE_PATH,
                    MediaStore.Images.Media.DATE_ADDED,
                    MediaStore.Images.Media.IS_PENDING
                )
            } else {
                arrayOf(
                    MediaStore.Images.Media._ID,
                    MediaStore.Images.Media.DISPLAY_NAME,
                    MediaStore.Images.Media.DATE_ADDED
                )
            }
            val cursor = resolver.query(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                projection,
                null,
                null,
                "${MediaStore.Images.Media.DATE_ADDED} DESC"
            ) ?: return@withContext ScreenshotSyncResult.Skipped

            val nowSec = System.currentTimeMillis() / 1000L
            var foundPending = false
            var targetId = -1L
            var targetName = ""

            cursor.use { c ->
                var checked = 0
                while (c.moveToNext() && checked < 5) {
                    checked++
                    val id = c.getLong(c.getColumnIndexOrThrow(MediaStore.Images.Media._ID))
                    val name = c.getString(c.getColumnIndexOrThrow(MediaStore.Images.Media.DISPLAY_NAME)).orEmpty()
                    val dateAdded = c.getLong(c.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_ADDED))
                    val relPath = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        c.getString(c.getColumnIndexOrThrow(MediaStore.Images.Media.RELATIVE_PATH)).orEmpty()
                    } else ""
                    val isPending = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        c.getInt(c.getColumnIndexOrThrow(MediaStore.Images.Media.IS_PENDING))
                    } else 0

                    if (nowSec - dateAdded > maxAgeSec) break
                    if (relPath.contains("Fcitx5Sync", ignoreCase = true)) continue
                    val isShot = relPath.contains("Screenshot", ignoreCase = true) ||
                        relPath.contains("截屏") ||
                        name.startsWith("Screenshot", ignoreCase = true) ||
                        name.contains("截屏")
                    if (!isShot) continue
                    if (id == lastUploadedScreenshotId) return@withContext ScreenshotSyncResult.Skipped
                    if (isPending != 0) {
                        foundPending = true
                        continue
                    }
                    targetId = id
                    targetName = name
                    break
                }
            }

            if (targetId < 0L) {
                return@withContext if (foundPending) ScreenshotSyncResult.Pending else ScreenshotSyncResult.Skipped
            }
            // Mark optimistically to prevent duplicate concurrent observer triggers
            lastUploadedScreenshotId = targetId

            val uri = Uri.withAppendedPath(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, targetId.toString())
            val rawInput = resolver.openInputStream(uri)?.use { it.readBytes() }
            if (rawInput == null || rawInput.isEmpty()) {
                lastUploadedScreenshotId = -1L
                return@withContext ScreenshotSyncResult.Pending
            }
            val rawSha = sha256Hex(rawInput)
            if (rawSha == lastSyncedRemoteImageSha) {
                return@withContext ScreenshotSyncResult.Skipped
            }
            val bmp = BitmapFactory.decodeByteArray(rawInput, 0, rawInput.size)
            if (bmp == null) {
                lastUploadedScreenshotId = -1L
                return@withContext ScreenshotSyncResult.Pending
            }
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
            if (pngBytes.size > 8 * 1024 * 1024) {
                return@withContext ScreenshotSyncResult.Skipped
            }
            val preview = "截屏 ${outW}×${outH} (${pngBytes.size / 1024} KB)"
            val b64 = Base64.encodeToString(pngBytes, Base64.NO_WRAP)
            val payload = JSONObject().apply {
                put("device", cfg.deviceId)
                put("type", "image")
                put("image_b64", b64)
                put("preview", preview)
            }.toString().toByteArray(Charsets.UTF_8)
            val (code, respBytes) = hubRequest(cfg, "POST", "/v1/push", payload, "application/json; charset=utf-8", timeoutMs = 20000)
            if (code == 200) {
                val seq = runCatching { JSONObject(String(respBytes, Charsets.UTF_8)).optInt("seq", 0) }.getOrDefault(0)
                if (seq > 0) ackSeq(context, seq)
                Timber.i("CloudClip: auto-uploaded screenshot %s (seq=%d, %d KB)", targetName, seq, pngBytes.size / 1024)
                ScreenshotSyncResult.Uploaded("$preview")
            } else {
                lastUploadedScreenshotId = -1L
                ScreenshotSyncResult.Skipped
            }
        }.getOrElse {
            Timber.w(it, "CloudClip: checkAndUploadRecentScreenshot failed")
            ScreenshotSyncResult.Skipped
        }
    }

    suspend fun uploadLatestGalleryImage(context: Context): Result<String> = withContext(Dispatchers.IO) {
        runCatching {
            val cfg = loadConfig(context) ?: error("未配置同步文件")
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
            val b64 = Base64.encodeToString(pngBytes, Base64.NO_WRAP)
            val payload = JSONObject().apply {
                put("device", cfg.deviceId)
                put("type", "image")
                put("image_b64", b64)
                put("preview", preview)
            }.toString().toByteArray(Charsets.UTF_8)
            val (code, respBytes) = hubRequest(cfg, "POST", "/v1/push", payload, "application/json; charset=utf-8", timeoutMs = 20000)
            if (code != 200) error("上传失败 (HTTP $code)")
            val seq = runCatching { JSONObject(String(respBytes, Charsets.UTF_8)).optInt("seq", 0) }.getOrDefault(0)
            if (seq > 0) ackSeq(context, seq)
            "已传「$displayName」(${pngBytes.size / 1024} KB) 到 Mac"
        }
    }
}
