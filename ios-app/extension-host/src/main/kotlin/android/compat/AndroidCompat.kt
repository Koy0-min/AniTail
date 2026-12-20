package android.content

import com.google.gson.Gson
import com.google.gson.reflect.TypeToken
import java.io.File

interface SharedPreferences {
    fun getAll(): Map<String, *>
    fun getString(key: String, defValue: String?): String?
    fun getStringSet(key: String, defValues: Set<String>?): Set<String>?
    fun getInt(key: String, defValue: Int): Int
    fun getLong(key: String, defValue: Long): Long
    fun getFloat(key: String, defValue: Float): Float
    fun getBoolean(key: String, defValue: Boolean): Boolean
    fun contains(key: String): Boolean
    fun edit(): Editor

    interface Editor {
        fun putString(key: String, value: String?): Editor
        fun putStringSet(key: String, values: Set<String>?): Editor
        fun putInt(key: String, value: Int): Editor
        fun putLong(key: String, value: Long): Editor
        fun putFloat(key: String, value: Float): Editor
        fun putBoolean(key: String, value: Boolean): Editor
        fun remove(key: String): Editor
        fun clear(): Editor
        fun commit(): Boolean
        fun apply()
    }
}

class FileSharedPreferences(private val file: File) : SharedPreferences {
    private val gson = Gson()
    private val data: MutableMap<String, Any?> = load()

    private fun load(): MutableMap<String, Any?> {
        if (!file.exists()) return mutableMapOf()
        return try {
            val type = object : TypeToken<MutableMap<String, Any?>>() {}.type
            gson.fromJson<MutableMap<String, Any?>>(file.readText(), type) ?: mutableMapOf()
        } catch (_: Exception) {
            mutableMapOf()
        }
    }

    private fun persist() {
        file.parentFile?.mkdirs()
        file.writeText(gson.toJson(data))
    }

    override fun getAll(): Map<String, *> = data.toMap()
    override fun getString(key: String, defValue: String?): String? = data[key] as? String ?: defValue
    @Suppress("UNCHECKED_CAST")
    override fun getStringSet(key: String, defValues: Set<String>?): Set<String>? =
        (data[key] as? List<String>)?.toSet() ?: defValues
    override fun getInt(key: String, defValue: Int): Int = (data[key] as? Number)?.toInt() ?: defValue
    override fun getLong(key: String, defValue: Long): Long = (data[key] as? Number)?.toLong() ?: defValue
    override fun getFloat(key: String, defValue: Float): Float = (data[key] as? Number)?.toFloat() ?: defValue
    override fun getBoolean(key: String, defValue: Boolean): Boolean = data[key] as? Boolean ?: defValue
    override fun contains(key: String): Boolean = data.containsKey(key)

    override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
        private val pending = mutableMapOf<String, Any?>()
        private val removals = mutableSetOf<String>()
        private var clearAll = false

        override fun putString(key: String, value: String?) = apply { pending[key] = value }
        override fun putStringSet(key: String, values: Set<String>?) = apply { pending[key] = values?.toList() }
        override fun putInt(key: String, value: Int) = apply { pending[key] = value }
        override fun putLong(key: String, value: Long) = apply { pending[key] = value }
        override fun putFloat(key: String, value: Float) = apply { pending[key] = value }
        override fun putBoolean(key: String, value: Boolean) = apply { pending[key] = value }
        override fun remove(key: String) = apply { removals.add(key) }
        override fun clear() = apply { clearAll = true }

        override fun commit(): Boolean {
            synchronized(data) {
                if (clearAll) data.clear()
                removals.forEach { data.remove(it) }
                data.putAll(pending)
                persist()
            }
            return true
        }

        override fun apply() {
            commit()
        }
    }
}

open class Context(private val dataDirPath: String = System.getProperty("java.io.tmpdir")) {
    private val prefsCache = mutableMapOf<String, SharedPreferences>()

    open fun getApplicationContext(): Context = this

    open fun getFilesDir(): File = File(dataDirPath, "files").apply { mkdirs() }
    open fun getCacheDir(): File = File(dataDirPath, "cache").apply { mkdirs() }

    open fun getSharedPreferences(name: String, mode: Int): SharedPreferences {
        return synchronized(prefsCache) {
            prefsCache.getOrPut(name) {
                FileSharedPreferences(File(File(dataDirPath, "prefs"), "$name.json"))
            }
        }
    }

    companion object {
        const val MODE_PRIVATE: Int = 0
    }
}
