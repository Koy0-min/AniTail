package android.app

import android.content.Context

open class Application(dataDirPath: String = System.getProperty("java.io.tmpdir")) : Context(dataDirPath) {
    open fun onCreate() {}
}
