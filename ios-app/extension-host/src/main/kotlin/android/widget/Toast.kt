package android.widget

import android.content.Context

/**
 * No-op Toast stub for the iOS JVM host.
 *
 * Tachiyomi/Aniyomi extensions call `Toast.makeText(...).show()` for progress
 * and error feedback; on iOS there is no toast UI here, so calls are dropped.
 * Diagnostics belong in `Documents/jvm.log` instead.
 */
open class Toast {
    open fun show() {}
    open fun setDuration(duration: Int) {}
    open fun setText(text: CharSequence?) {}
    open fun setGravity(gravity: Int, offsetX: Int, offsetY: Int) {}

    companion object {
        const val LENGTH_SHORT: Int = 1
        const val LENGTH_LONG: Int = 0

        @JvmStatic
        fun makeText(context: Context?, msg: CharSequence?, duration: Int): Toast = Toast()
    }
}