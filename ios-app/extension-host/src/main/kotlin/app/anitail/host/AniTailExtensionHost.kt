package app.anitail.host

import android.app.Application
import android.content.Context
import com.google.gson.Gson
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import eu.kanade.tachiyomi.animesource.AnimeCatalogueSource
import eu.kanade.tachiyomi.animesource.AnimeSource
import eu.kanade.tachiyomi.animesource.AnimeSourceFactory
import eu.kanade.tachiyomi.animesource.model.AnimeFilterList
import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.animesource.model.SEpisode
import eu.kanade.tachiyomi.animesource.online.AnimeHttpSource
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.source.CatalogueSource
import eu.kanade.tachiyomi.source.MangaSource
import eu.kanade.tachiyomi.source.Source
import eu.kanade.tachiyomi.source.SourceFactory
import eu.kanade.tachiyomi.source.model.FilterList
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.online.HttpSource
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.addSingleton
import java.io.File
import java.net.URLClassLoader
import java.util.concurrent.ConcurrentHashMap
import java.util.zip.ZipFile

/**
 * Single-entry JNI dispatcher for AniTail's on-device JVM extension host.
 * Runs Tachiyomi (manga) and Aniyomi (anime) `.jar` extensions converted from `.apk`s.
 */
object AniTailExtensionHost {
    private val gson = Gson()
    private val mangaSources = ConcurrentHashMap<String, Source>()
    private val animeSources = ConcurrentHashMap<String, AnimeSource>()
    private val loadedClassLoaders = ConcurrentHashMap<String, URLClassLoader>()

    @Volatile
    private var initialized = false

    private lateinit var networkHelper: NetworkHelper

    @Synchronized
    private fun ensureInitialized(dataDir: String? = null) {
        if (initialized) return
        val dir = dataDir ?: System.getProperty("anitail.data.dir") ?: System.getProperty("java.io.tmpdir")
        val app = Application(dir)
        val network = NetworkHelper()
        networkHelper = network
        val json = Json {
            ignoreUnknownKeys = true
            isLenient = true
        }
        Injekt.addSingleton(app)
        Injekt.addSingleton<Context>(app)
        Injekt.addSingleton(network)
        Injekt.addSingleton(json)
        initialized = true
    }

    /// Trivial zero-dependency method for Boot Self-Test Step (b).
    @JvmStatic
    fun selfTestPing(): String {
        println("[AniTailHost] selfTestPing() -> ok")
        return "ok"
    }

    @JvmStatic
    fun dispatch(requestJson: String): String {
        return try {
            val req = JsonParser.parseString(requestJson).asJsonObject
            val dataDir = req.get("dataDir")?.takeIf { !it.isJsonNull }?.asString
            ensureInitialized(dataDir)

            val op = req.get("op")?.asString ?: ""
            println("[AniTailHost] dispatch op=$op")

            when (op) {
                "ping" -> okResponse(
                    mapOf(
                        "javaVersion" to (System.getProperty("java.version") ?: "unknown"),
                        "mangaSources" to mangaSources.size,
                        "animeSources" to animeSources.size,
                    )
                )

                "convertApkOnly" -> handleConvertApkOnly(req)
                "installApk" -> handleInstallApk(req)
                "loadJar" -> handleLoadJar(req)
                "verifyJar" -> handleVerifyJar(req)

                // Networking / Cloudflare / WebView helpers
                "setUserAgent" -> handleSetUserAgent(req)
                "clearCookies" -> handleClearCookies()
                "setCookies" -> handleSetCookies(req)
                "getSourceBaseUrl" -> handleGetSourceBaseUrl(req)

                // Manga host API (eu.kanade.tachiyomi.extension.*)
                "getPopularManga" -> handlePopularManga(req)
                "getLatestManga" -> handleLatestManga(req)
                "getSearchManga" -> handleSearchManga(req)
                "getMangaDetails" -> handleMangaDetails(req)
                "getChapterList" -> handleChapterList(req)
                "getPageList" -> handlePageList(req)

                // Anime host API (eu.kanade.tachiyomi.animeextension.*)
                "getPopularAnime" -> handlePopularAnime(req)
                "getLatestAnime" -> handleLatestAnime(req)
                "getSearchAnime" -> handleSearchAnime(req)
                "getAnimeDetails" -> handleAnimeDetails(req)
                "getEpisodeList" -> handleEpisodeList(req)
                "getVideoList" -> handleVideoList(req)

                else -> errorResponse("Unknown op: $op")
            }
        } catch (t: Throwable) {
            t.printStackTrace(System.err)
            errorResponse("${t.javaClass.simpleName}: ${t.message ?: "unknown error"}")
        }
    }

    // MARK: - APK -> JAR installation & plugin loading

    private fun handleConvertApkOnly(req: JsonObject): String {
        val apkPath = req.get("apkPath").asString
        val jarPath = req.get("jarPath").asString

        val apkFile = File(apkPath)
        val jarFile = File(jarPath)
        println("[AniTailHost] convertApkOnly: ${apkFile.name} (${apkFile.length()} bytes) -> ${jarFile.name}")
        DexToJarConverter.convertApkToJar(apkFile, jarFile)
        println("[AniTailHost] convertApkOnly complete: ${jarFile.length()} bytes")
        return okResponse(
            mapOf(
                "jarPath" to jarFile.absolutePath,
                "jarBytes" to jarFile.length(),
            )
        )
    }

    private fun handleInstallApk(req: JsonObject): String {
        val apkPath = req.get("apkPath").asString
        val jarPath = req.get("jarPath").asString
        val pkgName = req.get("pkgName")?.takeIf { !it.isJsonNull }?.asString ?: ""

        val apkFile = File(apkPath)
        val jarFile = File(jarPath)
        println("[AniTailHost] installApk: ${apkFile.name} (${apkFile.length()} bytes) pkg=$pkgName")
        DexToJarConverter.convertApkToJar(apkFile, jarFile)

        val discovered = loadSourcesFromJar(jarFile, pkgName)
        println("[AniTailHost] installApk loaded ${discovered.size} source(s) for $pkgName")
        return okResponse(
            mapOf(
                "jarPath" to jarFile.absolutePath,
                "kind" to detectKind(pkgName, discovered),
                "sources" to discovered,
            )
        )
    }

    private fun handleLoadJar(req: JsonObject): String {
        val jarPath = req.get("jarPath").asString
        val pkgName = req.get("pkgName")?.takeIf { !it.isJsonNull }?.asString ?: ""
        println("[AniTailHost] loadJar: $jarPath pkg=$pkgName")
        val discovered = loadSourcesFromJar(File(jarPath), pkgName)
        println("[AniTailHost] loadJar discovered ${discovered.size} source(s)")
        return okResponse(
            mapOf(
                "jarPath" to jarPath,
                "kind" to detectKind(pkgName, discovered),
                "sources" to discovered,
            )
        )
    }

    private fun handleVerifyJar(req: JsonObject): String {
        val jarPath = req.get("jarPath").asString
        val jarFile = File(jarPath)
        val loader = loadedClassLoaders[jarFile.absolutePath]
            ?: URLClassLoader(arrayOf(jarFile.toURI().toURL()), this.javaClass.classLoader)
        val result = ExtensionJarVerifier.verifyJar(jarFile, loader)
        return okResponse(
            mapOf(
                "jarPath" to jarFile.absolutePath,
                "scannedClasses" to result.scannedClasses,
                "checkedExternalClasses" to result.checkedExternalClasses,
                "checkedExternalMethods" to result.checkedExternalMethods,
            )
        )
    }

    private fun detectKind(pkgName: String, sources: List<Map<String, Any>>): String {
        if (pkgName.startsWith("eu.kanade.tachiyomi.animeextension.")) return "anime"
        if (pkgName.startsWith("eu.kanade.tachiyomi.extension.")) return "manga"
        return (sources.firstOrNull()?.get("kind") as? String) ?: "manga"
    }

    private fun loadSourcesFromJar(jarFile: File, pkgName: String): List<Map<String, Any>> {
        require(jarFile.exists()) { "JAR not found: ${jarFile.absolutePath}" }
        val loader = URLClassLoader(arrayOf(jarFile.toURI().toURL()), this.javaClass.classLoader)
        ExtensionJarVerifier.verifyJar(jarFile, loader)
        loadedClassLoaders[jarFile.absolutePath] = loader

        val isAnimePkg = pkgName.startsWith("eu.kanade.tachiyomi.animeextension.")
        val discovered = mutableListOf<Map<String, Any>>()
        var scannedClasses = 0
        val skippedPrefixes = listOf(
            "kotlin.", "kotlinx.", "okhttp3.", "okio.", "org.jsoup.",
            "rx.", "com.google.", "androidx.", "android.", "java.", "javax."
        )

        ZipFile(jarFile).use { zip ->
            val entries = zip.entries()
            while (entries.hasMoreElements()) {
                val entry = entries.nextElement()
                if (entry.isDirectory || !entry.name.endsWith(".class") || entry.name.contains('$')) continue
                val className = entry.name.removeSuffix(".class").replace('/', '.')
                if (skippedPrefixes.any { className.startsWith(it) }) continue
                val matchesPkg = className.startsWith("eu.kanade.tachiyomi.") ||
                    (pkgName.isNotEmpty() && className.startsWith(pkgName))
                if (!matchesPkg) continue
                scannedClasses++

                val clazz = try {
                    Class.forName(className, false, loader)
                } catch (t: Throwable) {
                    System.err.println("[AniTailHost] loadSourcesFromJar: failed to load $className -> ${t.javaClass.name}: ${t.message}")
                    continue
                }
                if (clazz.isInterface || java.lang.reflect.Modifier.isAbstract(clazz.modifiers)) continue

                try {
                    when {
                        AnimeSourceFactory::class.java.isAssignableFrom(clazz) -> {
                            val factory = clazz.getDeclaredConstructor().newInstance() as AnimeSourceFactory
                            factory.createSources().forEach { registerAnimeSource(it, discovered) }
                        }

                        AnimeSource::class.java.isAssignableFrom(clazz) -> {
                            val src = clazz.getDeclaredConstructor().newInstance() as AnimeSource
                            registerAnimeSource(src, discovered)
                        }

                        !isAnimePkg && SourceFactory::class.java.isAssignableFrom(clazz) -> {
                            val factory = clazz.getDeclaredConstructor().newInstance() as SourceFactory
                            factory.createSources().forEach { registerMangaSource(it, discovered) }
                        }

                        !isAnimePkg && Source::class.java.isAssignableFrom(clazz) -> {
                            val src = clazz.getDeclaredConstructor().newInstance() as Source
                            registerMangaSource(src, discovered)
                        }
                    }
                } catch (t: Throwable) {
                    System.err.println("[AniTailHost] loadSourcesFromJar: failed to instantiate $className -> ${t.javaClass.name}: ${t.message}")
                }
            }
        }
        println("[AniTailHost] loadSourcesFromJar: scanned $scannedClasses candidate class(es), registered ${discovered.size} source(s)")
        return discovered
    }

    private fun handleSetUserAgent(req: JsonObject): String {
        val ua = req.get("userAgent")?.takeIf { !it.isJsonNull }?.asString?.trim() ?: ""
        val resolved = ua.ifEmpty { NetworkHelper.DEFAULT_USER_AGENT }
        networkHelper.defaultUserAgent = resolved
        println("[AniTailHost] defaultUserAgent updated -> $resolved")
        return okResponse(mapOf("userAgent" to resolved))
    }

    private fun handleClearCookies(): String {
        networkHelper.cookieJar.clearAll()
        println("[AniTailHost] Cleared JVM MemoryCookieJar")
        return okResponse(emptyMap())
    }

    private fun handleSetCookies(req: JsonObject): String {
        val url = req.get("url")?.takeIf { !it.isJsonNull }?.asString ?: ""
        val cookies = req.getAsJsonArray("cookies")
        val imported = networkHelper.importCookiesFromJson(url, cookies)
        println("[AniTailHost] Imported $imported cookie(s) from WebView for $url")
        return okResponse(mapOf("imported" to imported))
    }

    private fun handleGetSourceBaseUrl(req: JsonObject): String {
        val sourceId = req.get("sourceId").asString
        val baseUrl = (animeSources[sourceId] as? AnimeHttpSource)?.baseUrl
            ?: (mangaSources[sourceId] as? HttpSource)?.baseUrl
            ?: ""
        return okResponse(mapOf("baseUrl" to baseUrl))
    }

    private fun registerMangaSource(src: Source, out: MutableList<Map<String, Any>>) {
        val idStr = src.id.toString()
        mangaSources[idStr] = src
        out.add(
            mapOf(
                "id" to idStr,
                "name" to src.name,
                "lang" to src.lang,
                "supportsLatest" to ((src as? CatalogueSource)?.supportsLatest ?: false),
                "kind" to "manga",
                "baseUrl" to ((src as? HttpSource)?.baseUrl ?: ""),
            )
        )
    }

    private fun registerAnimeSource(src: AnimeSource, out: MutableList<Map<String, Any>>) {
        val idStr = src.id.toString()
        animeSources[idStr] = src
        out.add(
            mapOf(
                "id" to idStr,
                "name" to src.name,
                "lang" to src.lang,
                "supportsLatest" to ((src as? AnimeCatalogueSource)?.supportsLatest ?: false),
                "kind" to "anime",
                "baseUrl" to ((src as? AnimeHttpSource)?.baseUrl ?: ""),
            )
        )
    }

    // MARK: - Manga Host API

    private fun requireMangaSource(sourceId: String): Source =
        mangaSources[sourceId] ?: error("Manga source not loaded: $sourceId")

    private fun handlePopularManga(req: JsonObject): String {
        val src = requireMangaSource(req.get("sourceId").asString) as CatalogueSource
        val page = req.get("page")?.asInt ?: 1
        val result = runBlocking { src.getPopularManga(page) }
        return okResponse(
            mapOf(
                "hasNextPage" to result.hasNextPage,
                "items" to result.mangas.map { serializeManga(it) },
            )
        )
    }

    private fun handleLatestManga(req: JsonObject): String {
        val src = requireMangaSource(req.get("sourceId").asString) as CatalogueSource
        val page = req.get("page")?.asInt ?: 1
        val result = runBlocking { src.getLatestUpdates(page) }
        return okResponse(
            mapOf(
                "hasNextPage" to result.hasNextPage,
                "items" to result.mangas.map { serializeManga(it) },
            )
        )
    }

    private fun handleSearchManga(req: JsonObject): String {
        val src = requireMangaSource(req.get("sourceId").asString) as CatalogueSource
        val query = req.get("query")?.asString ?: ""
        val page = req.get("page")?.asInt ?: 1
        val result = runBlocking { src.getSearchManga(page, query, FilterList()) }
        return okResponse(
            mapOf(
                "hasNextPage" to result.hasNextPage,
                "items" to result.mangas.map { serializeManga(it) },
            )
        )
    }

    private fun handleMangaDetails(req: JsonObject): String {
        val src = requireMangaSource(req.get("sourceId").asString) as MangaSource
        val manga = SManga.create().apply {
            url = req.get("url").asString
            title = req.get("title")?.asString ?: ""
        }
        val details: SManga = runBlocking { src.getMangaDetails(manga) }
        return okResponse(mapOf("manga" to serializeManga(details)))
    }

    private fun handleChapterList(req: JsonObject): String {
        val src = requireMangaSource(req.get("sourceId").asString) as MangaSource
        val manga = SManga.create().apply {
            url = req.get("url").asString
            title = req.get("title")?.asString ?: ""
        }
        val chapters: List<SChapter> = runBlocking { src.getChapterList(manga) }
        return okResponse(
            mapOf(
                "chapters" to chapters.map { ch: SChapter ->
                    mapOf(
                        "url" to ch.url,
                        "name" to ch.name,
                        "chapterNumber" to ch.chapter_number,
                        "dateUpload" to ch.date_upload,
                        "scanlator" to (ch.scanlator ?: ""),
                    )
                }
            )
        )
    }

    private fun handlePageList(req: JsonObject): String {
        val src = requireMangaSource(req.get("sourceId").asString) as MangaSource
        val chapter = SChapter.create().apply {
            url = req.get("chapterUrl").asString
            name = req.get("chapterName")?.asString ?: ""
        }
        val pages: List<Page> = runBlocking { src.getPageList(chapter) }
        val headersMap = (src as? HttpSource)?.headers?.toMultimap()?.mapValues { it.value.joinToString(", ") }
            ?: emptyMap()
        return okResponse(
            mapOf(
                "headers" to headersMap,
                "pages" to pages.map { p: Page ->
                    mapOf(
                        "index" to p.index,
                        "url" to (p.imageUrl ?: p.url),
                    )
                },
            )
        )
    }

    // MARK: - Anime Host API

    private fun requireAnimeSource(sourceId: String): AnimeSource =
        animeSources[sourceId] ?: error("Anime source not loaded: $sourceId")

    private fun handlePopularAnime(req: JsonObject): String {
        val src = requireAnimeSource(req.get("sourceId").asString) as AnimeCatalogueSource
        val page = req.get("page")?.asInt ?: 1
        val result = runBlocking { src.getPopularAnime(page) }
        return okResponse(
            mapOf(
                "hasNextPage" to result.hasNextPage,
                "items" to result.animes.map { serializeAnime(it) },
            )
        )
    }

    private fun handleLatestAnime(req: JsonObject): String {
        val src = requireAnimeSource(req.get("sourceId").asString) as AnimeCatalogueSource
        val page = req.get("page")?.asInt ?: 1
        val result = runBlocking { src.getLatestUpdates(page) }
        return okResponse(
            mapOf(
                "hasNextPage" to result.hasNextPage,
                "items" to result.animes.map { serializeAnime(it) },
            )
        )
    }

    private fun handleSearchAnime(req: JsonObject): String {
        val src = requireAnimeSource(req.get("sourceId").asString) as AnimeCatalogueSource
        val query = req.get("query")?.asString ?: ""
        val page = req.get("page")?.asInt ?: 1
        val result = runBlocking { src.getSearchAnime(page, query, AnimeFilterList()) }
        return okResponse(
            mapOf(
                "hasNextPage" to result.hasNextPage,
                "items" to result.animes.map { serializeAnime(it) },
            )
        )
    }

    private fun handleAnimeDetails(req: JsonObject): String {
        val src = requireAnimeSource(req.get("sourceId").asString)
        val anime = SAnime.create().apply {
            url = req.get("url").asString
            title = req.get("title")?.asString ?: ""
        }
        val details = runBlocking { src.getAnimeDetails(anime) }
        return okResponse(mapOf("anime" to serializeAnime(details)))
    }

    private fun handleEpisodeList(req: JsonObject): String {
        val src = requireAnimeSource(req.get("sourceId").asString)
        val anime = SAnime.create().apply {
            url = req.get("url").asString
            title = req.get("title")?.asString ?: ""
        }
        val episodes = runBlocking { src.getEpisodeList(anime) }
        return okResponse(
            mapOf(
                "episodes" to episodes.map { ep ->
                    mapOf(
                        "url" to ep.url,
                        "name" to ep.name,
                        "episodeNumber" to ep.episode_number,
                        "dateUpload" to ep.date_upload,
                        "scanlator" to (ep.scanlator ?: ""),
                    )
                }
            )
        )
    }

    private fun handleVideoList(req: JsonObject): String {
        val src = requireAnimeSource(req.get("sourceId").asString)
        val ep = SEpisode.create().apply {
            url = req.get("episodeUrl").asString
            name = req.get("episodeName")?.asString ?: ""
        }
        val videos = runBlocking { src.getVideoList(ep) }
        val baseHeaders = (src as? AnimeHttpSource)?.headers?.toMultimap()?.mapValues { it.value.joinToString(", ") }
            ?: emptyMap()
        return okResponse(
            mapOf(
                "videos" to videos.map { v ->
                    val mergedHeaders = baseHeaders.toMutableMap()
                    v.headers?.toMultimap()?.forEach { (k, vals) ->
                        mergedHeaders[k] = vals.joinToString(", ")
                    }
                    mapOf(
                        "url" to v.videoUrl.ifEmpty { v.url },
                        "quality" to v.videoTitle,
                        "headers" to mergedHeaders,
                        "subtitles" to v.subtitleTracks.map { t ->
                            mapOf("url" to t.url, "lang" to t.lang)
                        },
                    )
                }
            )
        )
    }

    // MARK: - Helpers

    private fun serializeManga(m: SManga): Map<String, Any> = mapOf(
        "url" to m.url,
        "title" to m.title,
        "thumbnailUrl" to (m.thumbnail_url ?: ""),
        "author" to (m.author ?: ""),
        "description" to (m.description ?: ""),
        "genre" to (m.genre ?: ""),
    )

    private fun serializeAnime(a: SAnime): Map<String, Any> = mapOf(
        "url" to a.url,
        "title" to a.title,
        "thumbnailUrl" to (a.thumbnail_url ?: ""),
        "author" to (a.author ?: ""),
        "description" to (a.description ?: ""),
        "genre" to (a.genre ?: ""),
    )

    private fun okResponse(payload: Map<String, Any>): String {
        val map = LinkedHashMap<String, Any>()
        map["ok"] = true
        map.putAll(payload)
        return gson.toJson(map)
    }

    private fun errorResponse(message: String): String =
        gson.toJson(mapOf("ok" to false, "error" to message))
}
