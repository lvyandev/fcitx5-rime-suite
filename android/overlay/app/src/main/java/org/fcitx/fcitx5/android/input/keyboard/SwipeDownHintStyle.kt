/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 */
package org.fcitx.fcitx5.android.input.keyboard

import org.fcitx.fcitx5.android.R
import org.fcitx.fcitx5.android.data.prefs.ManagedPreferenceEnum

enum class SwipeDownHintStyle(override val stringRes: Int) : ManagedPreferenceEnum {
    Text(R.string.swipe_down_hint_text),
    Icon(R.string.swipe_down_hint_icon),
    Hidden(R.string.swipe_down_hint_hidden);
}
