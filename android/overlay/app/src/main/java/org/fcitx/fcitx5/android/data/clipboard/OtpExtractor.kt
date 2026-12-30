/*
 * Smart SMS / Notification OTP & verification code extractor.
 * Extracts 4-8 digit (or alphanumeric OTP) codes from full Chinese/English messages,
 * avoiding phone numbers, dates, prices, and URLs.
 */
package org.fcitx.fcitx5.android.data.clipboard

object OtpExtractor {

    private val PURE_DIGITS = Regex("^\\d{4,8}$")
    private val URL_PREFIX = Regex("https?://\\S+", RegexOption.IGNORE_CASE)
    private val KEYWORD_HINT = Regex(
        "(验证码|校验码|动态码|动态密码|动态口令|安全码|确认码|登录码|提取码|口令|短信码|" +
            "verification\\s*code|verify\\s*code|security\\s*code|passcode|one[- ]?time|otp|pin\\s*code|\\bcode\\b)",
        RegexOption.IGNORE_CASE
    )
    // Keyword followed within 16 chars by a 4-8 digit (or mixed alnum 4-8 with at least 2 digits) code
    private val AFTER_KEYWORD = Regex(
        "(?:验证码|校验码|动态码|动态密码|动态口令|安全码|确认码|登录码|提取码|口令|短信码|" +
            "verification\\s*code|verify\\s*code|security\\s*code|passcode|otp|code)" +
            "[\\s\\u3000:：为是\\(\\[【\"'“”]{0,12}([0-9]{4,8}|(?=[A-Za-z0-9]*\\d)(?=[A-Za-z0-9]*[A-Za-z])[A-Za-z0-9]{4,8})(?![0-9])",
        RegexOption.IGNORE_CASE
    )
    // Code appearing right before keyword, e.g. "849201 是您的验证码" or "849201 is your verification code"
    private val BEFORE_KEYWORD = Regex(
        "(?<![0-9A-Za-z])([0-9]{4,8})[\\s\\u3000]{0,6}(?:为|是|系|is\\s+your|is\\s+the).{0,10}" +
            "(?:验证码|校验码|动态码|安全码|确认码|登录码|code|otp|passcode)",
        RegexOption.IGNORE_CASE
    )
    // Fallback when message clearly mentions OTP keyword: first standalone 4-8 digit token (not part of date/phone/amount)
    private val STANDALONE_DIGITS = Regex("(?<![0-9\\-/.])([0-9]{4,8})(?![0-9元块¥$%年])")

    fun extract(rawText: String, sensitive: Boolean = false): String? {
        if (sensitive) return null
        val trimmed = rawText.trim()
        if (trimmed.isEmpty() || trimmed.length > 400) return null
        if (PURE_DIGITS.matches(trimmed)) return trimmed

        val cleaned = URL_PREFIX.replace(trimmed, " ")
        if (!KEYWORD_HINT.containsMatchIn(cleaned)) return null

        AFTER_KEYWORD.find(cleaned)?.groupValues?.getOrNull(1)?.let { code ->
            if (!isLikelyYear(code)) return code
        }
        BEFORE_KEYWORD.find(cleaned)?.groupValues?.getOrNull(1)?.let { code ->
            if (!isLikelyYear(code)) return code
        }
        for (m in STANDALONE_DIGITS.findAll(cleaned)) {
            val code = m.groupValues[1]
            if (!isLikelyYear(code)) return code
        }
        return null
    }

    private fun isLikelyYear(code: String): Boolean {
        if (code.length != 4) return false
        val y = code.toIntOrNull() ?: return false
        return y in 1990..2035
    }
}
