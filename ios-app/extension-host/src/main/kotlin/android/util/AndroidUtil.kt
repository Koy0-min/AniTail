package android.util

import java.util.Base64 as JBase64

object Log {
    @JvmStatic fun d(tag: String?, msg: String?): Int { return 0 }
    @JvmStatic fun i(tag: String?, msg: String?): Int { return 0 }
    @JvmStatic fun w(tag: String?, msg: String?): Int { return 0 }
    @JvmStatic fun w(tag: String?, msg: String?, tr: Throwable?): Int { return 0 }
    @JvmStatic fun e(tag: String?, msg: String?): Int { return 0 }
    @JvmStatic fun e(tag: String?, msg: String?, tr: Throwable?): Int { return 0 }
    @JvmStatic fun v(tag: String?, msg: String?): Int { return 0 }
}

object Base64 {
    const val DEFAULT = 0
    const val NO_PADDING = 1
    const val NO_WRAP = 2
    const val CRLF = 4
    const val URL_SAFE = 8

    @JvmStatic
    fun decode(str: String, flags: Int): ByteArray {
        val cleaned = str.trim().replace("\n", "").replace("\r", "")
        return if ((flags and URL_SAFE) != 0) {
            JBase64.getUrlDecoder().decode(cleaned)
        } else {
            JBase64.getDecoder().decode(cleaned)
        }
    }

    @JvmStatic
    fun decode(input: ByteArray, flags: Int): ByteArray = decode(String(input), flags)

    @JvmStatic
    fun encodeToString(input: ByteArray, flags: Int): String {
        val encoder = when {
            (flags and URL_SAFE) != 0 && (flags and NO_PADDING) != 0 -> JBase64.getUrlEncoder().withoutPadding()
            (flags and URL_SAFE) != 0 -> JBase64.getUrlEncoder()
            (flags and NO_PADDING) != 0 -> JBase64.getEncoder().withoutPadding()
            else -> JBase64.getEncoder()
        }
        return encoder.encodeToString(input)
    }

    @JvmStatic
    fun encode(input: ByteArray, flags: Int): ByteArray = encodeToString(input, flags).toByteArray()
}
