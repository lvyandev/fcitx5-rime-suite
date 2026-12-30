/*
 * Custom refined typography manager for sleek keyboard & candidate rendering.
 */
package org.fcitx.fcitx5.android.data.theme

import android.content.Context
import android.graphics.Typeface
import android.os.Build
import androidx.core.content.res.ResourcesCompat
import org.fcitx.fcitx5.android.R
import org.fcitx.fcitx5.android.data.theme.ThemePrefs.FontStyle
import org.fcitx.fcitx5.android.utils.appContext
import java.io.File

object FontManager {

    private val customFontDir: File by lazy {
        File(appContext.getExternalFilesDir(null), "font").also { it.mkdirs() }
    }

    private var cachedStyle: FontStyle? = null
    private var cachedCandidateWeight: Int = -1
    private var cachedKeyFont: Typeface? = null
    private var cachedAltKeyFont: Typeface? = null
    private var cachedCjkFont: Typeface? = null
    private var cachedCustomMtime: Long = -1L

    private fun isAsciiOnly(text: CharSequence?): Boolean {
        if (text.isNullOrEmpty()) return true
        for (i in 0 until text.length) {
            if (text[i].code > 0x7F) return false
        }
        return true
    }

    private fun systemWithWeight(weight: Int): Typeface {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            Typeface.create(Typeface.SANS_SERIF, weight, false)
        } else {
            if (weight <= 350) Typeface.create("sans-serif-light", Typeface.NORMAL)
            else Typeface.SANS_SERIF
        }
    }

    private fun loadCustomFontFile(): Typeface? {
        val file = customFontDir.listFiles { f ->
            f.isFile && (f.extension.equals("ttf", true) || f.extension.equals("otf", true))
        }?.minByOrNull { it.name } ?: return null
        cachedCustomMtime = file.lastModified()
        return runCatching { Typeface.createFromFile(file) }.getOrNull()
    }

    private fun ensureCache(ctx: Context) {
        val style = ThemeManager.prefs.fontStyle.getValue()
        val candWeight = ThemeManager.prefs.candidateFontWeight.getValue()
        val needsReload = if (style == FontStyle.CustomFile) {
            val file = customFontDir.listFiles { f ->
                f.isFile && (f.extension.equals("ttf", true) || f.extension.equals("otf", true))
            }?.minByOrNull { it.name }
            cachedStyle != style || cachedCandidateWeight != candWeight || (file?.lastModified() ?: -1L) != cachedCustomMtime
        } else {
            cachedStyle != style || cachedCandidateWeight != candWeight
        }
        if (!needsReload) return

        val interLight = runCatching { ResourcesCompat.getFont(ctx, R.font.inter_light) }.getOrNull()
        val interRegular = runCatching { ResourcesCompat.getFont(ctx, R.font.inter_regular) }.getOrNull()

        when (style) {
            FontStyle.InterSlim -> {
                cachedKeyFont = interLight ?: systemWithWeight(320)
                cachedAltKeyFont = interRegular ?: systemWithWeight(400)
                cachedCjkFont = systemWithWeight(candWeight)
            }
            FontStyle.InterRegular -> {
                cachedKeyFont = interRegular ?: systemWithWeight(400)
                cachedAltKeyFont = interRegular ?: systemWithWeight(400)
                cachedCjkFont = systemWithWeight(candWeight.coerceAtLeast(380))
            }
            FontStyle.SystemLight -> {
                cachedKeyFont = systemWithWeight(320)
                cachedAltKeyFont = systemWithWeight(360)
                cachedCjkFont = systemWithWeight(candWeight)
            }
            FontStyle.SystemDefault -> {
                cachedKeyFont = Typeface.DEFAULT
                cachedAltKeyFont = Typeface.DEFAULT
                cachedCjkFont = Typeface.DEFAULT
            }
            FontStyle.CustomFile -> {
                val custom = loadCustomFontFile()
                if (custom != null) {
                    cachedKeyFont = custom
                    cachedAltKeyFont = custom
                    cachedCjkFont = custom
                } else {
                    cachedKeyFont = interLight ?: systemWithWeight(320)
                    cachedAltKeyFont = interRegular ?: systemWithWeight(400)
                    cachedCjkFont = systemWithWeight(candWeight)
                }
            }
        }
        cachedStyle = style
        cachedCandidateWeight = candWeight
    }

    fun invalidate() {
        cachedStyle = null
        cachedCandidateWeight = -1
    }

    fun keyTypeface(ctx: Context, text: CharSequence? = null): Typeface {
        ensureCache(ctx)
        return if (isAsciiOnly(text)) {
            cachedKeyFont ?: Typeface.SANS_SERIF
        } else {
            cachedCjkFont ?: Typeface.SANS_SERIF
        }
    }

    fun altKeyTypeface(ctx: Context): Typeface {
        ensureCache(ctx)
        return cachedAltKeyFont ?: Typeface.SANS_SERIF
    }

    fun candidateTypeface(ctx: Context): Typeface {
        ensureCache(ctx)
        return cachedCjkFont ?: Typeface.SANS_SERIF
    }
}
