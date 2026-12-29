package com.apart.remote

import android.view.KeyEvent

object VK {
    const val BACK = 0x08; const val TAB = 0x09; const val ENTER = 0x0D; const val SHIFT = 0x10; const val CTRL = 0x11; const val ALT = 0x12
    const val ESC = 0x1B; const val SPACE = 0x20; const val PG_UP = 0x21; const val PG_DN = 0x22; const val END = 0x23; const val HOME = 0x24
    const val LEFT = 0x25; const val UP = 0x26; const val RIGHT = 0x27; const val DOWN = 0x28
    const val PRT_SC = 0x2C; const val INS = 0x2D; const val DEL = 0x2E; const val D = 0x44; const val Q = 0x51; const val WIN = 0x5B; const val F1 = 0x70

    fun f(n: Int) = F1 + n - 1

    private val punct = mapOf(
        ' ' to 0x20, '-' to 0xBD, '=' to 0xBB, '[' to 0xDB, ']' to 0xDD, ';' to 0xBA, '\'' to 0xDE,
        ',' to 0xBC, '.' to 0xBE, '/' to 0xBF, '\\' to 0xDC, '`' to 0xC0, '\n' to 0x0D,
    )

    private val cyrillic = "йцукенгшщзхъфывапролджэячсмитьбюё".zip("qwertyuiop[]asdfghjkl;'zxcvbnm,.`").toMap()

    fun forChar(c: Char): Int? {
        val lower = c.lowercaseChar()
        val base = cyrillic[lower] ?: lower
        return when (base) {
            in 'a'..'z' -> base.code - 32
            in '0'..'9' -> base.code
            else -> punct[base]
        }
    }

    private val hardware = mapOf(
        KeyEvent.KEYCODE_ENTER to ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER to ENTER, KeyEvent.KEYCODE_ESCAPE to ESC,
        KeyEvent.KEYCODE_DEL to BACK, KeyEvent.KEYCODE_FORWARD_DEL to DEL, KeyEvent.KEYCODE_TAB to TAB, KeyEvent.KEYCODE_SPACE to SPACE,
        KeyEvent.KEYCODE_MINUS to 0xBD, KeyEvent.KEYCODE_EQUALS to 0xBB, KeyEvent.KEYCODE_LEFT_BRACKET to 0xDB, KeyEvent.KEYCODE_RIGHT_BRACKET to 0xDD,
        KeyEvent.KEYCODE_BACKSLASH to 0xDC, KeyEvent.KEYCODE_SEMICOLON to 0xBA, KeyEvent.KEYCODE_APOSTROPHE to 0xDE, KeyEvent.KEYCODE_GRAVE to 0xC0,
        KeyEvent.KEYCODE_COMMA to 0xBC, KeyEvent.KEYCODE_PERIOD to 0xBE, KeyEvent.KEYCODE_SLASH to 0xBF, KeyEvent.KEYCODE_CAPS_LOCK to 0x14,
        KeyEvent.KEYCODE_SYSRQ to PRT_SC, KeyEvent.KEYCODE_SCROLL_LOCK to 0x91, KeyEvent.KEYCODE_BREAK to 0x13, KeyEvent.KEYCODE_INSERT to INS,
        KeyEvent.KEYCODE_MOVE_HOME to HOME, KeyEvent.KEYCODE_MOVE_END to END, KeyEvent.KEYCODE_PAGE_UP to PG_UP, KeyEvent.KEYCODE_PAGE_DOWN to PG_DN,
        KeyEvent.KEYCODE_DPAD_LEFT to LEFT, KeyEvent.KEYCODE_DPAD_RIGHT to RIGHT, KeyEvent.KEYCODE_DPAD_UP to UP, KeyEvent.KEYCODE_DPAD_DOWN to DOWN,
        KeyEvent.KEYCODE_CTRL_LEFT to 0xA2, KeyEvent.KEYCODE_CTRL_RIGHT to 0xA3, KeyEvent.KEYCODE_SHIFT_LEFT to 0xA0, KeyEvent.KEYCODE_SHIFT_RIGHT to 0xA1,
        KeyEvent.KEYCODE_ALT_LEFT to 0xA4, KeyEvent.KEYCODE_ALT_RIGHT to 0xA5, KeyEvent.KEYCODE_META_LEFT to WIN, KeyEvent.KEYCODE_META_RIGHT to 0x5C,
        KeyEvent.KEYCODE_NUM_LOCK to 0x90, KeyEvent.KEYCODE_NUMPAD_ADD to 0x6B, KeyEvent.KEYCODE_NUMPAD_SUBTRACT to 0x6D,
        KeyEvent.KEYCODE_NUMPAD_MULTIPLY to 0x6A, KeyEvent.KEYCODE_NUMPAD_DIVIDE to 0x6F, KeyEvent.KEYCODE_NUMPAD_DOT to 0x6E,
    )

    fun fromAndroid(code: Int): Int? = when (code) {
        in KeyEvent.KEYCODE_A..KeyEvent.KEYCODE_Z -> 0x41 + code - KeyEvent.KEYCODE_A
        in KeyEvent.KEYCODE_0..KeyEvent.KEYCODE_9 -> 0x30 + code - KeyEvent.KEYCODE_0
        in KeyEvent.KEYCODE_F1..KeyEvent.KEYCODE_F12 -> F1 + code - KeyEvent.KEYCODE_F1
        in KeyEvent.KEYCODE_NUMPAD_0..KeyEvent.KEYCODE_NUMPAD_9 -> 0x60 + code - KeyEvent.KEYCODE_NUMPAD_0
        else -> hardware[code]
    }
}
