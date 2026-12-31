package org.fcitx.fcitx5.android.core

import android.content.Context
import timber.log.Timber
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Lightweight persistent diagnostic log + routine Rime tip suppression window.
 * Stored at `<externalFilesDir>/logs/fcitx5-error.log` so issues remain inspectable
 * long after Android/ColorOS logcat ring buffers rotate.
 */
object FcitxDiagLog {

    private const val MAX_BYTES = 96 * 1024L
    private const val KEEP_BYTES = 48 * 1024
    private val writeLock = Any()

    @Volatile
    private var suppressRoutineRimeTipsUntilMs: Long = 0L

    fun suppressRoutineRimeTips(durationMs: Long) {
        val target = System.currentTimeMillis() + durationMs
        if (target > suppressRoutineRimeTipsUntilMs) {
            suppressRoutineRimeTipsUntilMs = target
        }
    }

    fun shouldSuppressRoutineTip(message: String): Boolean {
        if (System.currentTimeMillis() >= suppressRoutineRimeTipsUntilMs) return false
        val lower = message.lowercase(Locale.ROOT)
        // Never suppress genuine error / failure notifications
        if (lower.contains("error") || lower.contains("fail") ||
            message.contains("错误") || message.contains("失败")
        ) {
            return false
        }
        return message.contains("正在进行维护程序") ||
            lower.contains("under maintenance") ||
            message.contains("就绪") ||
            lower.contains("is ready")
    }

    fun append(context: Context, tag: String, message: String) {
        try {
            val ext = context.getExternalFilesDir(null) ?: return
            val dir = File(ext, "logs")
            if (!dir.exists()) dir.mkdirs()
            val file = File(dir, "fcitx5-error.log")
            val ts = SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US).format(Date())
            val clean = message.replace('\r', ' ').replace('\n', ' ').trim()
            val line = "[$ts] [$tag] $clean\n"
            synchronized(writeLock) {
                file.appendText(line, Charsets.UTF_8)
                if (file.length() > MAX_BYTES) {
                    val raw = file.readBytes()
                    if (raw.size > KEEP_BYTES) {
                        var start = raw.size - KEEP_BYTES
                        while (start < raw.size && raw[start] != '\n'.code.toByte()) {
                            start++
                        }
                        if (start + 1 < raw.size) start++
                        file.writeBytes(raw.copyOfRange(start, raw.size))
                    }
                }
            }
        } catch (e: Exception) {
            Timber.w(e, "FcitxDiagLog: append failed")
        }
    }
}
