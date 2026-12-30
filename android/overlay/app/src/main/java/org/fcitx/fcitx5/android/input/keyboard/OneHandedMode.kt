/*
 * SPDX-License-Identifier: LGPL-2.1-or-later
 */
package org.fcitx.fcitx5.android.input.keyboard

import org.fcitx.fcitx5.android.R
import org.fcitx.fcitx5.android.data.prefs.ManagedPreferenceEnum

enum class OneHandedMode(override val stringRes: Int) : ManagedPreferenceEnum {
    Off(R.string.one_handed_mode_off),
    Left(R.string.one_handed_mode_left),
    Right(R.string.one_handed_mode_right);
}
