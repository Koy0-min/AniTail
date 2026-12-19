package eu.kanade.tachiyomi.animesource

import eu.kanade.tachiyomi.animesource.model.AnimeFilterList
import eu.kanade.tachiyomi.animesource.model.AnimesPage
import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.animesource.model.SEpisode
import eu.kanade.tachiyomi.animesource.model.Video
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.source.asJsoup
import okhttp3.Headers
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import org.jsoup.nodes.Document
import org.jsoup.nodes.Element
import rx.Observable
import uy.kohesive.injekt.injectLazy

interface AnimeSource {
    val id: Long
    val name: String
    val lang: String get() = ""

    fun fetchAnimeDetails(anime: SAnime): Observable<SAnime> = Observable.just(anime)
    fun fetchEpisodeList(anime: SAnime): Observable<List<SEpisode>> = Observable.just(emptyList())
    fun fetchVideoList(episode: SEpisode): Observable<List<Video>> = Observable.just(emptyList())

    suspend fun getAnimeDetails(anime: SAnime): SAnime = fetchAnimeDetails(anime).toBlocking().first()
    suspend fun getEpisodeList(anime: SAnime): List<SEpisode> = fetchEpisodeList(anime).toBlocking().first()
    suspend fun getVideoList(episode: SEpisode): List<Video> = fetchVideoList(episode).toBlocking().first()
}

interface AnimeCatalogueSource : AnimeSource {
    val supportsLatest: Boolean

    fun fetchPopularAnime(page: Int): Observable<AnimesPage>
    fun fetchSearchAnime(page: Int, query: String, filters: AnimeFilterList): Observable<AnimesPage>
    fun fetchLatestUpdates(page: Int): Observable<AnimesPage>
    fun getFilterList(): AnimeFilterList = AnimeFilterList()

    suspend fun getPopularAnime(page: Int): AnimesPage = fetchPopularAnime(page).toBlocking().first()
    suspend fun getSearchAnime(page: Int, query: String, filters: AnimeFilterList): AnimesPage =
        fetchSearchAnime(page, query, filters).toBlocking().first()
    suspend fun getLatestUpdates(page: Int): AnimesPage = fetchLatestUpdates(page).toBlocking().first()
}

interface AnimeSourceFactory {
    fun createSources(): List<AnimeSource>
}

interface ConfigurableAnimeSource : AnimeSource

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

    protected abstract fun popularAnimeRequest(page: Int): Request
    protected abstract fun popularAnimeParse(response: Response): AnimesPage

    protected abstract fun searchAnimeRequest(page: Int, query: String, filters: AnimeFilterList): Request
    protected abstract fun searchAnimeParse(response: Response): AnimesPage

    protected abstract fun latestUpdatesRequest(page: Int): Request
    protected abstract fun latestUpdatesParse(response: Response): AnimesPage

    protected open fun animeDetailsRequest(anime: SAnime): Request =
        Request.Builder().url(baseUrl + anime.url).headers(headers).build()
    protected abstract fun animeDetailsParse(response: Response): SAnime

    protected open fun episodeListRequest(anime: SAnime): Request =
        Request.Builder().url(baseUrl + anime.url).headers(headers).build()
    protected abstract fun episodeListParse(response: Response): List<SEpisode>

    protected open fun videoListRequest(episode: SEpisode): Request =
        Request.Builder().url(baseUrl + episode.url).headers(headers).build()
    protected abstract fun videoListParse(response: Response): List<Video>

    override fun fetchPopularAnime(page: Int): Observable<AnimesPage> =
        Observable.fromCallable {
            client.newCall(popularAnimeRequest(page)).execute().use { popularAnimeParse(it) }
        }

    override fun fetchSearchAnime(page: Int, query: String, filters: AnimeFilterList): Observable<AnimesPage> =
        Observable.fromCallable {
            client.newCall(searchAnimeRequest(page, query, filters)).execute().use { searchAnimeParse(it) }
        }

    override fun fetchLatestUpdates(page: Int): Observable<AnimesPage> =
        Observable.fromCallable {
            client.newCall(latestUpdatesRequest(page)).execute().use { latestUpdatesParse(it) }
        }

    override fun fetchAnimeDetails(anime: SAnime): Observable<SAnime> =
        Observable.fromCallable {
            client.newCall(animeDetailsRequest(anime)).execute().use { animeDetailsParse(it) }
        }

    override fun fetchEpisodeList(anime: SAnime): Observable<List<SEpisode>> =
        Observable.fromCallable {
            client.newCall(episodeListRequest(anime)).execute().use { episodeListParse(it) }
        }

    override fun fetchVideoList(episode: SEpisode): Observable<List<Video>> =
        Observable.fromCallable {
            client.newCall(videoListRequest(episode)).execute().use { videoListParse(it) }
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

    protected abstract fun videoListSelector(): String
    protected abstract fun videoFromElement(element: Element): Video
    override fun videoListParse(response: Response): List<Video> =
        response.asJsoup().select(videoListSelector()).map { videoFromElement(it) }
}
