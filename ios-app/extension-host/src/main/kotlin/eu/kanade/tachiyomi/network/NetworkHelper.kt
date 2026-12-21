package eu.kanade.tachiyomi.network

import app.anitail.host.CloudflareBridge
import com.google.gson.JsonParser
import okhttp3.Cookie
import okhttp3.CookieJar
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import okhttp3.Response
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

class MemoryCookieJar : CookieJar {
    private val store = ConcurrentHashMap<String, MutableList<Cookie>>()

    override fun saveFromResponse(url: HttpUrl, cookies: List<Cookie>) {
        if (cookies.isEmpty()) return
        addCookies(url, cookies)
    }

    fun addCookies(url: HttpUrl, cookies: List<Cookie>) {
        if (cookies.isEmpty()) return
        val now = System.currentTimeMillis()
        for (cookie in cookies) {
            val domainKey = cookie.domain.lowercase().trimStart('.')
            val bucket = store.computeIfAbsent(domainKey) { mutableListOf() }
            synchronized(bucket) {
                bucket.removeAll {
                    it.expiresAt < now ||
                        (it.name == cookie.name && it.domain.equals(cookie.domain, ignoreCase = true) && it.path == cookie.path)
                }
                if (cookie.expiresAt >= now) {
                    bucket.add(cookie)
                }
            }
        }
    }

    override fun loadForRequest(url: HttpUrl): List<Cookie> {
        val now = System.currentTimeMillis()
        val matched = mutableListOf<Cookie>()
        val host = url.host.lowercase()
        for ((domainKey, bucket) in store) {
            if (host != domainKey && !host.endsWith(".$domainKey")) continue
            synchronized(bucket) {
                bucket.removeAll { it.expiresAt < now }
                for (cookie in bucket) {
                    if (cookie.matches(url)) {
                        matched.add(cookie)
                    }
                }
            }
        }
        return matched
    }

    fun clearAll() {
        store.clear()
    }
}

open class NetworkHelper {
    @Volatile
    var defaultUserAgent: String = DEFAULT_USER_AGENT

    open fun defaultUserAgentProvider(): String = defaultUserAgent

    val cookieJar: MemoryCookieJar = MemoryCookieJar()

    private val cfLock = Any()
    private val lastCfSolveByHost = ConcurrentHashMap<String, Long>()

    private val defaultHeadersInterceptor = Interceptor { chain ->
        val original = chain.request()
        val builder = original.newBuilder()
        if (original.header("User-Agent").isNullOrBlank()) {
            builder.header("User-Agent", defaultUserAgentProvider())
        }
        if (original.header("Accept").isNullOrBlank()) {
            builder.header("Accept", DEFAULT_ACCEPT)
        }
        if (original.header("Accept-Language").isNullOrBlank()) {
            builder.header("Accept-Language", DEFAULT_ACCEPT_LANGUAGE)
        }
        chain.proceed(builder.build())
    }

    private val httpErrorLoggingInterceptor = Interceptor { chain ->
        val request = chain.request()
        val response = chain.proceed(request)
        if (!response.isSuccessful) {
            val server = response.header("server") ?: "-"
            val cfRay = response.header("cf-ray") ?: "-"
            val cfMitigated = response.header("cf-mitigated") ?: "-"
            System.err.println(
                "[NetworkHelper] HTTP ${response.code} ${request.method} ${request.url} " +
                    "| server=$server cf-ray=$cfRay cf-mitigated=$cfMitigated"
            )
        }
        response
    }

    private val cloudflareInterceptor = Interceptor { chain ->
        val request = chain.request()
        val response = chain.proceed(request)

        if (!isCloudflareChallenge(response)) {
            return@Interceptor response
        }

        val host = request.url.host.lowercase()
        val requestUa = request.header("User-Agent")?.takeIf { it.isNotBlank() } ?: defaultUserAgentProvider()
        println("[CloudflareInterceptor] Detected Cloudflare challenge (HTTP ${response.code}) for ${request.url}")

        var retryUa = requestUa
        var solved = false

        synchronized(cfLock) {
            val lastSolved = lastCfSolveByHost[host] ?: 0L
            if (System.currentTimeMillis() - lastSolved < 10_000L) {
                println("[CloudflareInterceptor] Reusing recent Cloudflare solve for $host")
                solved = true
                retryUa = defaultUserAgentProvider()
            } else {
                val rawJson = CloudflareBridge.solveChallenge(request.url.toString(), requestUa)
                if (!rawJson.isNullOrBlank()) {
                    try {
                        val obj = JsonParser.parseString(rawJson).asJsonObject
                        val ok = obj.get("ok")?.asBoolean ?: false
                        if (ok) {
                            val returnedUa = obj.get("userAgent")?.takeIf { !it.isJsonNull }?.asString
                            if (!returnedUa.isNullOrBlank()) {
                                retryUa = returnedUa
                            }
                            val cookiesArr = obj.getAsJsonArray("cookies")
                            val imported = parseCookieJsonArray(request.url, cookiesArr)
                            cookieJar.addCookies(request.url, imported)
                            lastCfSolveByHost[host] = System.currentTimeMillis()
                            println("[CloudflareInterceptor] Imported ${imported.size} cookie(s) for $host; retrying request")
                            solved = true
                        } else {
                            val err = obj.get("error")?.takeIf { !it.isJsonNull }?.asString ?: "cancelled"
                            System.err.println("[CloudflareInterceptor] WebView challenge did not complete for $host: $err")
                        }
                    } catch (t: Throwable) {
                        System.err.println("[CloudflareInterceptor] Failed to parse solver response: ${t.message}")
                    }
                }
            }
        }

        if (!solved) {
            return@Interceptor response
        }

        response.close()
        val retryRequest = request.newBuilder()
            .header("User-Agent", retryUa)
            .build()
        chain.proceed(retryRequest)
    }

    open val client: OkHttpClient = OkHttpClient.Builder()
        .cookieJar(cookieJar)
        .connectTimeout(30, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .callTimeout(60, TimeUnit.SECONDS)
        .followRedirects(true)
        .followSslRedirects(true)
        .addInterceptor(defaultHeadersInterceptor)
        .addInterceptor(cloudflareInterceptor)
        .addNetworkInterceptor(httpErrorLoggingInterceptor)
        .build()

    open val cloudflareClient: OkHttpClient
        get() = client

    fun importCookiesFromJson(urlString: String, cookiesJson: com.google.gson.JsonArray?): Int {
        val httpUrl = urlString.toHttpUrlOrNull() ?: return 0
        val parsed = parseCookieJsonArray(httpUrl, cookiesJson)
        cookieJar.addCookies(httpUrl, parsed)
        return parsed.size
    }

    private fun isCloudflareChallenge(response: Response): Boolean {
        if (response.code !in CLOUDFLARE_ERROR_CODES) return false
        val server = response.header("server")?.lowercase() ?: ""
        val cfMitigated = response.header("cf-mitigated")?.lowercase() ?: ""
        val cfRay = response.header("cf-ray")
        return server in CLOUDFLARE_SERVER_HEADERS ||
            cfMitigated == "challenge" ||
            !cfRay.isNullOrBlank()
    }

    private fun parseCookieJsonArray(
        fallbackUrl: HttpUrl,
        cookiesArr: com.google.gson.JsonArray?,
    ): List<Cookie> {
        if (cookiesArr == null || cookiesArr.size() == 0) return emptyList()
        val result = ArrayList<Cookie>(cookiesArr.size())
        for (el in cookiesArr) {
            if (!el.isJsonObject) continue
            val c = el.asJsonObject
            val name = c.get("name")?.takeIf { !it.isJsonNull }?.asString?.trim() ?: continue
            val value = c.get("value")?.takeIf { !it.isJsonNull }?.asString ?: continue
            if (name.isEmpty()) continue
            val rawDomain = c.get("domain")?.takeIf { !it.isJsonNull }?.asString?.trim()
                ?.takeIf { it.isNotEmpty() } ?: fallbackUrl.host
            val normalizedDomain = rawDomain.trimStart('.')
            val path = c.get("path")?.takeIf { !it.isJsonNull }?.asString?.takeIf { it.startsWith("/") } ?: "/"
            val secure = c.get("secure")?.takeIf { !it.isJsonNull }?.asBoolean ?: false
            val httpOnly = c.get("httpOnly")?.takeIf { !it.isJsonNull }?.asBoolean ?: false
            val expiresAt = c.get("expiresAt")?.takeIf { !it.isJsonNull }?.asLong ?: Long.MAX_VALUE

            try {
                val builder = Cookie.Builder()
                    .name(name)
                    .value(value)
                    .path(path)
                if (rawDomain.startsWith(".")) {
                    builder.domain(normalizedDomain)
                } else {
                    builder.hostOnlyDomain(normalizedDomain)
                }
                if (expiresAt > System.currentTimeMillis() && expiresAt < Long.MAX_VALUE) {
                    builder.expiresAt(expiresAt)
                }
                if (secure) builder.secure()
                if (httpOnly) builder.httpOnly()
                result.add(builder.build())
            } catch (_: Throwable) {
                // Skip malformed cookie entries
            }
        }
        return result
    }

    companion object {
        const val DEFAULT_USER_AGENT: String =
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"
        private const val DEFAULT_ACCEPT: String =
            "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
        private const val DEFAULT_ACCEPT_LANGUAGE: String =
            "en-US,en;q=0.9"
        private val CLOUDFLARE_ERROR_CODES = setOf(403, 503)
        private val CLOUDFLARE_SERVER_HEADERS = setOf("cloudflare", "cloudflare-nginx")
    }
}
