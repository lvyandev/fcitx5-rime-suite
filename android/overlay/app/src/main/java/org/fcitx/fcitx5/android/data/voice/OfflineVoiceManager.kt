/*
 * On-device offline SenseVoice-Small ASR engine (powered by sherpa-onnx).
 * Supports mixed Chinese/English speech with automatic punctuation & ITN, zero network latency.
 */
package org.fcitx.fcitx5.android.data.voice

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import androidx.core.content.ContextCompat
import com.k2fsa.sherpa.onnx.OfflineModelConfig
import com.k2fsa.sherpa.onnx.OfflineRecognizer
import com.k2fsa.sherpa.onnx.OfflineRecognizerConfig
import com.k2fsa.sherpa.onnx.OfflineSenseVoiceModelConfig
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import timber.log.Timber
import java.io.File
import kotlin.math.sqrt

object OfflineVoiceManager {

    private const val SAMPLE_RATE = 16000
    private const val MAX_SECONDS = 30
    private const val SILENCE_STOP_MS = 1800L
    private const val SPEECH_RMS_THRESHOLD = 0.018f

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile
    private var recognizer: OfflineRecognizer? = null

    @Volatile
    private var recordJob: Job? = null

    @Volatile
    var isRecording: Boolean = false
        private set

    private val hotwordFixes: List<Pair<Regex, String>> = listOf(
        Regex("(?i)道克|多克|docker") to "Docker",
        Regex("(?i)flutter|弗拉特") to "Flutter",
        Regex("(?i)github|吉特哈布") to "GitHub",
        Regex("(?i)rustdesk|拉斯戴斯克") to "RustDesk",
        Regex("(?i)tailscale|泰尔斯凯尔") to "Tailscale",
        Regex("(?i)fcitx5|小企鹅5") to "Fcitx5",
        Regex("(?i)webdav") to "WebDAV",
        Regex("(?i)nginx") to "Nginx",
        Regex("小河双拼|小和双拼") to "小鹤双拼",
        Regex("雾松拼音|无松拼音") to "雾凇拼音",
    )

    fun modelDir(context: Context): File {
        val ext = context.getExternalFilesDir(null) ?: context.filesDir
        return File(ext, "asr/sense-voice")
    }

    fun isModelInstalled(context: Context): Boolean {
        val dir = modelDir(context)
        return File(dir, "model.int8.onnx").isFile && File(dir, "tokens.txt").isFile
    }

    fun hasMicPermission(context: Context): Boolean {
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun ensureRecognizer(context: Context): OfflineRecognizer? {
        recognizer?.let { return it }
        synchronized(this) {
            recognizer?.let { return it }
            val dir = modelDir(context)
            val model = File(dir, "model.int8.onnx")
            val tokens = File(dir, "tokens.txt")
            if (!model.isFile || !tokens.isFile) return null
            return try {
                val svConfig = OfflineSenseVoiceModelConfig(
                    model = model.absolutePath,
                    language = "auto",
                    useInverseTextNormalization = true
                )
                val modelConfig = OfflineModelConfig(
                    senseVoice = svConfig,
                    tokens = tokens.absolutePath,
                    numThreads = 4,
                    debug = false,
                    provider = "cpu"
                )
                val cfg = OfflineRecognizerConfig(modelConfig = modelConfig)
                OfflineRecognizer(assetManager = null, config = cfg).also {
                    recognizer = it
                    Timber.i("OfflineVoiceManager: SenseVoice INT8 initialized")
                }
            } catch (t: Throwable) {
                Timber.e(t, "OfflineVoiceManager: init failed")
                null
            }
        }
    }

    fun preloadAsync(context: Context) {
        if (!isModelInstalled(context)) return
        scope.launch { ensureRecognizer(context) }
    }

    @SuppressLint("MissingPermission")
    fun toggleRecording(
        context: Context,
        onStateText: (String) -> Unit,
        onFinished: (String?) -> Unit
    ) {
        if (isRecording) {
            isRecording = false
            return
        }
        if (!hasMicPermission(context)) {
            onFinished(null)
            onStateText("请在系统应用权限中开启「麦克风」")
            return
        }
        if (!isModelInstalled(context)) {
            onFinished(null)
            onStateText("离线语音模型未就绪（asr/sense-voice）")
            return
        }

        isRecording = true
        onStateText("🎙️ 正在聆听… 再次点击结束")

        recordJob?.cancel()
        recordJob = scope.launch {
            val minBuf = AudioRecord.getMinBufferSize(
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            ).coerceAtLeast(3200)
            val recorder = try {
                AudioRecord(
                    MediaRecorder.AudioSource.VOICE_RECOGNITION,
                    SAMPLE_RATE,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    minBuf * 2
                )
            } catch (t: Throwable) {
                Timber.e(t, "AudioRecord creation failed")
                isRecording = false
                withContext(Dispatchers.Main) {
                    onStateText("无法访问麦克风")
                    onFinished(null)
                }
                return@launch
            }

            if (recorder.state != AudioRecord.STATE_INITIALIZED) {
                recorder.release()
                isRecording = false
                withContext(Dispatchers.Main) {
                    onStateText("麦克风初始化失败")
                    onFinished(null)
                }
                return@launch
            }

            // Warm recognizer while starting mic
            val rec = ensureRecognizer(context)
            if (rec == null) {
                recorder.release()
                isRecording = false
                withContext(Dispatchers.Main) {
                    onStateText("离线语音引擎加载失败")
                    onFinished(null)
                }
                return@launch
            }

            val maxSamples = SAMPLE_RATE * MAX_SECONDS
            val samples = FloatArray(maxSamples)
            var totalSamples = 0
            val chunk = ShortArray(1600) // 100ms chunks
            var heardSpeech = false
            var lastSpeechAt = System.currentTimeMillis()
            var lastUiTick = 0L

            try {
                recorder.startRecording()
                while (isActive && isRecording && totalSamples < maxSamples) {
                    val read = recorder.read(chunk, 0, chunk.size)
                    if (read <= 0) continue
                    var sumSq = 0.0
                    val copyLen = minOf(read, maxSamples - totalSamples)
                    for (i in 0 until copyLen) {
                        val f = chunk[i] / 32768.0f
                        samples[totalSamples + i] = f
                        sumSq += (f * f)
                    }
                    totalSamples += copyLen
                    val rms = sqrt(sumSq / read.coerceAtLeast(1)).toFloat()
                    val now = System.currentTimeMillis()
                    if (rms >= SPEECH_RMS_THRESHOLD) {
                        heardSpeech = true
                        lastSpeechAt = now
                    } else if (heardSpeech && (now - lastSpeechAt) >= SILENCE_STOP_MS) {
                        isRecording = false
                        break
                    }
                    if (now - lastUiTick >= 220L) {
                        lastUiTick = now
                        val sec = totalSamples / SAMPLE_RATE
                        val bars = when {
                            rms > 0.10f -> "▂▄▆█"
                            rms > 0.05f -> "▂▄▆"
                            rms > 0.02f -> "▂▄"
                            else -> "▂"
                        }
                        withContext(Dispatchers.Main) {
                            onStateText("🎙️ 聆听中 $bars (${sec}s) · 点击结束")
                        }
                    }
                }
            } finally {
                isRecording = false
                runCatching { recorder.stop() }
                runCatching { recorder.release() }
            }

            if (totalSamples < SAMPLE_RATE / 4) {
                withContext(Dispatchers.Main) { onFinished(null) }
                return@launch
            }

            withContext(Dispatchers.Main) {
                onStateText("✨ 离线语音识别中…")
            }

            val text = try {
                val stream = rec.createStream()
                try {
                    val pcm = if (totalSamples == samples.size) samples else samples.copyOf(totalSamples)
                    stream.acceptWaveform(pcm, SAMPLE_RATE)
                    rec.decode(stream)
                    postProcess(rec.getResult(stream).text)
                } finally {
                    stream.release()
                }
            } catch (t: Throwable) {
                Timber.e(t, "SenseVoice decode failed")
                ""
            }

            withContext(Dispatchers.Main) {
                onFinished(text.ifBlank { null })
            }
        }
    }

    private fun postProcess(raw: String): String {
        var s = raw.trim()
        if (s.isEmpty()) return ""
        // Strip SenseVoice metadata tokens if any leaked
        s = s.replace(Regex("<\\|[^|]+\\|>"), "").trim()
        for ((re, replacement) in hotwordFixes) {
            s = re.replace(s, replacement)
        }
        // Clean spaces between Chinese characters while keeping CN-EN spacing tidy
        s = s.replace(Regex("([\\u4e00-\\u9fff])\\s+([\\u4e00-\\u9fff])"), "$1$2")
        s = s.replace(Regex("([\\u4e00-\\u9fff])([A-Za-z0-9])"), "$1 $2")
        s = s.replace(Regex("([A-Za-z0-9])([\\u4e00-\\u9fff])"), "$1 $2")
        return s.trim()
    }
}
