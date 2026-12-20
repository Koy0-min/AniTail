package android.graphics

import java.io.InputStream

open class Bitmap(val bytes: ByteArray = ByteArray(0))

object BitmapFactory {
    @JvmStatic
    fun decodeStream(stream: InputStream?): Bitmap? {
        if (stream == null) return null
        return Bitmap(stream.readBytes())
    }

    @JvmStatic
    fun decodeByteArray(data: ByteArray, offset: Int, length: Int): Bitmap? {
        if (length <= 0) return null
        return Bitmap(data.copyOfRange(offset, (offset + length).coerceAtMost(data.size)))
    }
}
