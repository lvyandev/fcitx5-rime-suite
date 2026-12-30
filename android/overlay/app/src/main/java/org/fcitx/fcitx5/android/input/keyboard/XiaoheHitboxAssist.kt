/*
 * Xiaohe Shuangpin (小鹤双拼) initial -> valid finals table for subtle touch hitbox tolerance.
 * Derived directly from standard Mandarin syllables and double_pinyin_flypy mapping.
 */
package org.fcitx.fcitx5.android.input.keyboard

object XiaoheHitboxAssist {

    private fun chars(s: String): Set<Char> = s.toSet()

    // Exact valid Xiaohe final keys after a given initial (standard Mandarin + flypy algebra)
    private val INITIAL_TO_FINALS: Map<String, Set<Char>> = mapOf(
        "b" to chars("aoiudwcjfhgpnmbsk"),
        "p" to chars("aoiudwczjfhgpnmbk"),
        "m" to chars("aoeiudwczjfhgpnmqbk"),
        "f" to chars("aouwzjfhg"),
        "d" to chars("aeiudwczjfhgspnmqkxovr"),
        "t" to chars("aeiudwczjhgspnmkovry"),
        "n" to chars("aeiuvdwczjfhgspnmqblkovrt"),
        "l" to chars("aeiuvdwczjhgspnmqblkovryt"),
        "g" to chars("aeudwczjfhgsxokvryl"),
        "k" to chars("aeudwczjfhgsxokvryl"),
        "h" to chars("aeudwczjfhgsxokvryl"),
        "j" to chars("iuvxpnqmblkstry"),
        "q" to chars("iuvxpnqmblkstry"),
        "x" to chars("iuvxpnqmblkstry"),
        "zh" to chars("aeiudwczjfhgsxokvryl"),
        "v" to chars("aeiudwczjfhgsxokvryl"),
        "ch" to chars("aeiudczjfhgsxokvryl"),
        "i" to chars("aeiudczjfhgsxokvryl"),
        "sh" to chars("aeiudwczjfhgsxokvryl"),
        "u" to chars("aeiudwczjfhgsxokvryl"),
        "r" to chars("eiuczjfhgsovry"),
        "z" to chars("aeiudwczjfhgsovry"),
        "c" to chars("aeiudczjfhgsovry"),
        "s" to chars("aeiudczjfhgsovry"),
        "y" to chars("aeiouc zjbhksrty".replace(" ", "")),
        "w" to chars("aoudwjfhg"),
        "a" to chars("adjhc"),
        "e" to chars("ewfgr"),
        "o" to chars("oz")
    )

    /**
     * Given the formatted Rime preedit string (e.g. "wei le zh", "ni h", "w"),
     * returns the set of valid Xiaohe final letters if the cursor is right after
     * a single unfinished initial; otherwise returns null (no hitbox bias).
     */
    fun expectedFinalsForPreedit(preedit: String): Set<Char>? {
        if (preedit.isEmpty()) return null
        // Strip prompts such as " 〔💡 ...〕" or " 〔🌐 译英〕"
        val clean = preedit.substringBefore(" 〔").trimEnd()
        if (clean.isEmpty()) return null
        // Skip special triggers (URLs, paths, dev helpers, aux code, uppercase commands)
        if (clean.contains('`') || clean.contains('/') || clean.contains(':') || clean.contains('.')) {
            return null
        }
        val lastToken = clean.substringAfterLast(' ').substringAfterLast('\'')
        if (lastToken.isEmpty() || lastToken.length > 2) return null
        if (!lastToken.all { it in 'a'..'z' }) return null
        return INITIAL_TO_FINALS[lastToken]
    }
}
