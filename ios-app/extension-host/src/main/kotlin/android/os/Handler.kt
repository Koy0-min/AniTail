package android.os

class Looper private constructor() {
    companion object {
        private val mainLooperInstance = Looper()
        @JvmStatic fun getMainLooper(): Looper = mainLooperInstance
        @JvmStatic fun myLooper(): Looper = mainLooperInstance
    }
}

open class Handler(val looper: Looper = Looper.getMainLooper()) {
    fun post(r: Runnable): Boolean {
        r.run()
        return true
    }

    fun postDelayed(r: Runnable, delayMillis: Long): Boolean {
        r.run()
        return true
    }
}
