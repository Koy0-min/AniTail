package android.net

import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.nio.charset.StandardCharsets

open class Uri private constructor(private val raw: String) {
    private val parsed: URI? = try {
        URI(raw)
    } catch (_: Exception) {
        null
    }

    val scheme: String? get() = parsed?.scheme
    val host: String? get() = parsed?.host
    val path: String? get() = parsed?.path
    val query: String? get() = parsed?.query
    val lastPathSegment: String? get() = path?.trimEnd('/')?.substringAfterLast('/')

    fun getQueryParameter(key: String): String? {
        val q = parsed?.rawQuery ?: return null
        for (pair in q.split('&')) {
            val idx = pair.indexOf('=')
            val k = if (idx >= 0) pair.substring(0, idx) else pair
            if (decode(k) == key) {
                return if (idx >= 0) decode(pair.substring(idx + 1)) else ""
            }
        }
        return null
    }

    fun buildUpon(): Builder = Builder(raw)

    override fun toString(): String = raw

    class Builder(initial: String = "") {
        private var scheme: String? = null
        private var authority: String? = null
        private val pathSegments = mutableListOf<String>()
        private val queryParams = mutableListOf<Pair<String, String>>()

        init {
            if (initial.isNotEmpty()) {
                try {
                    val u = URI(initial)
                    scheme = u.scheme
                    authority = u.rawAuthority
                    u.path?.split('/')?.filter { it.isNotEmpty() }?.let { pathSegments.addAll(it) }
                    u.rawQuery?.split('&')?.filter { it.isNotEmpty() }?.forEach { pair ->
                        val idx = pair.indexOf('=')
                        if (idx >= 0) {
                            queryParams.add(decode(pair.substring(0, idx)) to decode(pair.substring(idx + 1)))
                        } else {
                            queryParams.add(decode(pair) to "")
                        }
                    }
                } catch (_: Exception) {
                }
            }
        }

        fun scheme(s: String) = apply { scheme = s }
        fun authority(a: String) = apply { authority = a }
        fun appendPath(segment: String) = apply { pathSegments.add(encode(segment)) }
        fun appendEncodedPath(segment: String) = apply { pathSegments.add(segment.trimStart('/')) }
        fun appendQueryParameter(key: String, value: String) = apply { queryParams.add(key to value) }
        fun clearQuery() = apply { queryParams.clear() }

        fun build(): Uri {
            val sb = StringBuilder()
            if (!scheme.isNullOrEmpty()) sb.append(scheme).append("://")
            if (!authority.isNullOrEmpty()) sb.append(authority)
            if (pathSegments.isNotEmpty()) sb.append("/").append(pathSegments.joinToString("/"))
            if (queryParams.isNotEmpty()) {
                sb.append("?")
                sb.append(queryParams.joinToString("&") { (k, v) -> "${encode(k)}=${encode(v)}" })
            }
            return Uri(sb.toString())
        }
    }

    companion object {
        @JvmStatic
        fun parse(uriString: String): Uri = Uri(uriString)

        @JvmStatic
        fun encode(s: String): String = URLEncoder.encode(s, StandardCharsets.UTF_8.name()).replace("+", "%20")

        @JvmStatic
        fun decode(s: String): String = URLDecoder.decode(s, StandardCharsets.UTF_8.name())
    }
}
