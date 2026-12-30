/*
 * ClearURLs-inspired clipboard URL tracking parameter sanitizer with safe dev whitelist.
 */
package org.fcitx.fcitx5.android.data.clipboard

import java.net.URI

object UrlSanitizer {

    private val URL_REGEX = Regex("""https?://[^\s<>"'\]）】」』，。！？；、]+""")

    private val DEV_WHITELIST_HOSTS = setOf(
        "localhost",
        "127.0.0.1",
        "github.com",
        "api.github.com",
        "raw.githubusercontent.com",
        "gitlab.com"
    )

    private val UNIVERSAL_PREFIXES = listOf("utm_", "pf_rd_", "pd_rd_", "spm_")

    private val UNIVERSAL_PARAMS = setOf(
        "fbclid", "gclid", "dclid", "msclkid", "yclid", "twclid",
        "mc_cid", "mc_eid", "igshid", "igsh", "_hsenc", "_hsmi",
        "mkt_tok", "spm", "scm", "from_spmid", "share_source",
        "share_medium", "share_plat", "share_session_id", "share_tag",
        "share_times", "share_from", "share_from_user_hidden", "share_id",
        "sharer_sharetime", "sharer_shareid", "mpshare", "chksm",
        "srcid", "isappinstalled", "from"
    )

    private val HOST_SPECIFIC_PARAMS: List<Pair<String, Set<String>>> = listOf(
        "bilibili.com" to setOf(
            "vd_source", "spm_id_from", "buvid", "is_story_h5", "mid",
            "up_id", "bbid", "ts", "plat_id", "unique_k", "timestamp",
            "csource", "seid", "search_source", "vt"
        ),
        "b23.tv" to setOf("vd_source", "spm_id_from", "buvid", "ts"),
        "taobao.com" to setOf(
            "ut_sk", "suid", "shareUniqueId", "un", "share_crt_v", "un_site",
            "sp_abtk", "tbSocialPopKey", "sp_tk", "cpp", "shareurl",
            "short_name", "bxsign", "app", "priceTId", "xxc", "abbucket",
            "rn", "ns", "ali_trackid"
        ),
        "tmall.com" to setOf(
            "ut_sk", "suid", "shareUniqueId", "un", "share_crt_v", "un_site",
            "sp_abtk", "tbSocialPopKey", "sp_tk", "cpp", "shareurl",
            "short_name", "bxsign", "app", "priceTId", "xxc", "abbucket"
        ),
        "xiaohongshu.com" to setOf(
            "xsec_source", "xhsshare", "appuid", "apptime", "exSource",
            "app_platform", "app_version", "share_from_user_hidden", "author_share"
        ),
        "mp.weixin.qq.com" to setOf(
            "chksm", "mpshare", "scene", "srcid", "sharer_sharetime",
            "sharer_shareid", "from", "isappinstalled", "poc_token", "subscene"
        ),
        "jd.com" to setOf("gx", "gxd", "ad_od", "cu", "utm_source", "utm_medium", "utm_campaign", "utm_term"),
        "zhihu.com" to setOf("share_code", "utm_psn", "utm_oi", "utm_id", "utm_division"),
        "douyin.com" to setOf("previous_page", "enter_from", "u_code", "did", "iid", "with_sec_did"),
        "youtube.com" to setOf("si", "feature", "pp"),
        "youtu.be" to setOf("si", "feature"),
        "amazon." to setOf("ref", "ref_", "tag", "qid", "sr", "dib", "dib_tag", "crid", "sprefix")
    )

    private fun isSafeDevHost(host: String): Boolean {
        val h = host.lowercase()
        if (h in DEV_WHITELIST_HOSTS) return true
        if (h.endsWith(".local") || h.endsWith(".lan") || h.endsWith(".internal")) return true
        if (h.startsWith("10.") || h.startsWith("192.168.") || h.startsWith("100.")) return true
        if (h.startsWith("172.")) {
            val second = h.removePrefix("172.").substringBefore('.').toIntOrNull()
            if (second != null && second in 16..31) return true
        }
        return false
    }

    private fun shouldStripParam(host: String, key: String): Boolean {
        val lk = key.lowercase()
        if (UNIVERSAL_PREFIXES.any { lk.startsWith(it) }) return true
        if (lk in UNIVERSAL_PARAMS) return true
        val lh = host.lowercase()
        for ((domain, params) in HOST_SPECIFIC_PARAMS) {
            if (lh == domain || lh.endsWith(".$domain") || lh.contains(domain)) {
                if (key in params || lk in params) return true
            }
        }
        return false
    }

    fun sanitizeSingleUrl(rawUrl: String): String {
        val qIdx = rawUrl.indexOf('?')
        if (qIdx < 0) return rawUrl
        val uri = try {
            URI(rawUrl)
        } catch (_: Exception) {
            return rawUrl
        }
        val host = uri.host ?: return rawUrl
        if (isSafeDevHost(host)) return rawUrl

        val fragIdx = rawUrl.indexOf('#', qIdx)
        val base = rawUrl.substring(0, qIdx)
        val query = if (fragIdx >= 0) rawUrl.substring(qIdx + 1, fragIdx) else rawUrl.substring(qIdx + 1)
        val fragment = if (fragIdx >= 0) rawUrl.substring(fragIdx) else ""
        if (query.isEmpty()) return rawUrl

        val kept = mutableListOf<String>()
        var changed = false
        for (pair in query.split('&')) {
            if (pair.isEmpty()) continue
            val eqIdx = pair.indexOf('=')
            val key = if (eqIdx >= 0) pair.substring(0, eqIdx) else pair
            if (shouldStripParam(host, key)) {
                changed = true
            } else {
                kept.add(pair)
            }
        }
        if (!changed) return rawUrl
        return if (kept.isEmpty()) {
            base + fragment
        } else {
            "$base?${kept.joinToString("&")}$fragment"
        }
    }

    fun sanitizeText(text: String): String {
        if (!text.contains("http://") && !text.contains("https://")) return text
        return URL_REGEX.replace(text) { m -> sanitizeSingleUrl(m.value) }
    }
}
