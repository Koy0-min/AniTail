package eu.kanade.tachiyomi.animesource.online

import eu.kanade.tachiyomi.animesource.AnimeCatalogueSource
import eu.kanade.tachiyomi.animesource.model.AnimeFilterList
import eu.kanade.tachiyomi.animesource.model.AnimesPage
import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.animesource.model.SEpisode
import eu.kanade.tachiyomi.animesource.model.Video
import eu.kanade.tachiyomi.network.GET
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.network.asObservableSuccess
import eu.kanade.tachiyomi.util.asJsoup
import okhttp3.Headers
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import org.jsoup.nodes.Document
import org.jsoup.nodes.Element
import rx.Observable
import uy.kohesive.injekt.injectLazy

abstract class AnimeHttpSource : AnimeCatalogueSource {
    protected val network: NetworkHelper by injectLazy()

    abstract val baseUrl: String
    open val versionId: Int = 1

    override val id: Long by lazy {
        val key = "${name.lowercase()}/$lang/$versionId"
        val bytes = java.security.MessageDigest.getInstance("MD5").digest(key.toByteArray())
        (0..7).map { bytes[it].toLong() and 0xff shl 8 * (7 - it) }.reduce(Long::or) and Long.MAX_VALUE
    }

    open val headers: Headers by lazy { headersBuilder().build() }
    open val client: OkHttpClient get() = network.client

    protected open fun headersBuilder(): Headers.Builder = Headers.Builder().apply {
        add("User-Agent", network.defaultUserAgent)
    }

    override fun toString(): String = "$name (${lang.uppercase()})"

    // Popular
    protected abstract fun popularAnimeRequest(page: Int): Request
    protected abstract fun popularAnimeParse(response: Response): AnimesPage

    override fun fetchPopularAnime(page: Int): Observable<AnimesPage> =
        client.newCall(popularAnimeRequest(page))
            .asObservableSuccess()
            .map { response -> response.use { popularAnimeParse(it) } }

    // Search
    protected abstract fun searchAnimeRequest(page: Int, query: String, filters: AnimeFilterList): Request
    protected abstract fun searchAnimeParse(response: Response): AnimesPage

    override fun fetchSearchAnime(page: Int, query: String, filters: AnimeFilterList): Observable<AnimesPage> =
        client.newCall(searchAnimeRequest(page, query, filters))
            .asObservableSuccess()
            .map { response -> response.use { searchAnimeParse(it) } }

    // Latest
    protected abstract fun latestUpdatesRequest(page: Int): Request
    protected abstract fun latestUpdatesParse(response: Response): AnimesPage

    override fun fetchLatestUpdates(page: Int): Observable<AnimesPage> =
        client.newCall(latestUpdatesRequest(page))
            .asObservableSuccess()
            .map { response -> response.use { latestUpdatesParse(it) } }

    // Details
    open fun getAnimeUrl(anime: SAnime): String = animeDetailsRequest(anime).url.toString()

    protected open fun animeDetailsRequest(anime: SAnime): Request =
        GET(baseUrl + anime.url, headers)

    protected abstract fun animeDetailsParse(response: Response): SAnime

    override fun fetchAnimeDetails(anime: SAnime): Observable<SAnime> =
        client.newCall(animeDetailsRequest(anime))
            .asObservableSuccess()
            .map { response -> response.use { animeDetailsParse(it).apply { initialized = true } } }

    // Episodes
    open fun getEpisodeUrl(episode: SEpisode): String = baseUrl + episode.url

    protected open fun episodeListRequest(anime: SAnime): Request =
        GET(baseUrl + anime.url, headers)

    protected abstract fun episodeListParse(response: Response): List<SEpisode>

    override fun fetchEpisodeList(anime: SAnime): Observable<List<SEpisode>> =
        client.newCall(episodeListRequest(anime))
            .asObservableSuccess()
            .map { response -> response.use { episodeListParse(it) } }

    // Videos
    protected open fun videoListRequest(episode: SEpisode): Request =
        GET(baseUrl + episode.url, headers)

    protected open fun videoListParse(response: Response): List<Video> =
        throw UnsupportedOperationException("videoListParse not implemented")

    open fun List<Video>.sort(): List<Video> = this

    override fun fetchVideoList(episode: SEpisode): Observable<List<Video>> =
        client.newCall(videoListRequest(episode))
            .asObservableSuccess()
            .map { response -> response.use { videoListParse(it).sort() } }

    protected open fun videoUrlRequest(video: Video): Request = GET(video.url, headers)
    protected open fun videoUrlParse(response: Response): String =
        throw UnsupportedOperationException("videoUrlParse not implemented")

    open fun fetchVideoUrl(video: Video): Observable<String> =
        client.newCall(videoUrlRequest(video))
            .asObservableSuccess()
            .map { response -> response.use { videoUrlParse(it) } }

    open fun setUrlWithoutDomain(url: String): String {
        return try {
            val uri = java.net.URI(url.replace(" ", "%20"))
            var out = uri.rawPath ?: url
            if (uri.rawQuery != null) out += "?" + uri.rawQuery
            if (uri.rawFragment != null) out += "#" + uri.rawFragment
            out
        } catch (_: Exception) {
            url
        }
    }
}

abstract class ParsedAnimeHttpSource : AnimeHttpSource() {
    protected abstract fun popularAnimeSelector(): String
    protected abstract fun popularAnimeFromElement(element: Element): SAnime
    protected abstract fun popularAnimeNextPageSelector(): String?

    override fun popularAnimeParse(response: Response): AnimesPage {
        val doc = response.asJsoup()
        val list = doc.select(popularAnimeSelector()).map { popularAnimeFromElement(it) }
        val hasNext = popularAnimeNextPageSelector()?.let { doc.select(it).first() != null } ?: false
        return AnimesPage(list, hasNext)
    }

    protected abstract fun searchAnimeSelector(): String
    protected abstract fun searchAnimeFromElement(element: Element): SAnime
    protected abstract fun searchAnimeNextPageSelector(): String?

    override fun searchAnimeParse(response: Response): AnimesPage {
        val doc = response.asJsoup()
        val list = doc.select(searchAnimeSelector()).map { searchAnimeFromElement(it) }
        val hasNext = searchAnimeNextPageSelector()?.let { doc.select(it).first() != null } ?: false
        return AnimesPage(list, hasNext)
    }

    protected abstract fun latestUpdatesSelector(): String
    protected abstract fun latestUpdatesFromElement(element: Element): SAnime
    protected abstract fun latestUpdatesNextPageSelector(): String?

    override fun latestUpdatesParse(response: Response): AnimesPage {
        val doc = response.asJsoup()
        val list = doc.select(latestUpdatesSelector()).map { latestUpdatesFromElement(it) }
        val hasNext = latestUpdatesNextPageSelector()?.let { doc.select(it).first() != null } ?: false
        return AnimesPage(list, hasNext)
    }

    protected abstract fun animeDetailsParse(document: Document): SAnime
    override fun animeDetailsParse(response: Response): SAnime = animeDetailsParse(response.asJsoup())

    protected abstract fun episodeListSelector(): String
    protected abstract fun episodeFromElement(element: Element): SEpisode
    override fun episodeListParse(response: Response): List<SEpisode> =
        response.asJsoup().select(episodeListSelector()).map { episodeFromElement(it) }

    protected open fun videoListSelector(): String =
        throw UnsupportedOperationException("videoListSelector not implemented")

    protected open fun videoFromElement(element: Element): Video =
        throw UnsupportedOperationException("videoFromElement not implemented")

    protected open fun videoUrlParse(document: Document): String =
        throw UnsupportedOperationException("videoUrlParse not implemented")

    override fun videoListParse(response: Response): List<Video> =
        response.asJsoup().select(videoListSelector()).map { videoFromElement(it) }

    override fun videoUrlParse(response: Response): String = videoUrlParse(response.asJsoup())
}
