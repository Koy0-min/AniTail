package eu.kanade.tachiyomi.source

import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.source.model.FilterList
import eu.kanade.tachiyomi.source.model.MangasPage
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import okhttp3.Headers
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import org.jsoup.Jsoup
import org.jsoup.nodes.Document
import org.jsoup.nodes.Element
import rx.Observable
import uy.kohesive.injekt.injectLazy

interface Source {
    val id: Long
    val name: String
    val lang: String get() = ""

    fun fetchMangaDetails(manga: SManga): Observable<SManga> = Observable.just(manga)
    fun fetchChapterList(manga: SManga): Observable<List<SChapter>> = Observable.just(emptyList())
    fun fetchPageList(chapter: SChapter): Observable<List<Page>> = Observable.just(emptyList())

    suspend fun getMangaDetails(manga: SManga): SManga = fetchMangaDetails(manga).toBlocking().first()
    suspend fun getChapterList(manga: SManga): List<SChapter> = fetchChapterList(manga).toBlocking().first()
    suspend fun getPageList(chapter: SChapter): List<Page> = fetchPageList(chapter).toBlocking().first()
}

interface CatalogueSource : Source {
    val supportsLatest: Boolean

    fun fetchPopularManga(page: Int): Observable<MangasPage>
    fun fetchSearchManga(page: Int, query: String, filters: FilterList): Observable<MangasPage>
    fun fetchLatestUpdates(page: Int): Observable<MangasPage>
    fun getFilterList(): FilterList = FilterList()

    suspend fun getPopularManga(page: Int): MangasPage = fetchPopularManga(page).toBlocking().first()
    suspend fun getSearchManga(page: Int, query: String, filters: FilterList): MangasPage =
        fetchSearchManga(page, query, filters).toBlocking().first()
    suspend fun getLatestUpdates(page: Int): MangasPage = fetchLatestUpdates(page).toBlocking().first()
}

interface SourceFactory {
    fun createSources(): List<Source>
}

interface ConfigurableSource : Source

abstract class HttpSource : CatalogueSource {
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

    protected abstract fun popularMangaRequest(page: Int): Request
    protected abstract fun popularMangaParse(response: Response): MangasPage

    protected abstract fun searchMangaRequest(page: Int, query: String, filters: FilterList): Request
    protected abstract fun searchMangaParse(response: Response): MangasPage

    protected abstract fun latestUpdatesRequest(page: Int): Request
    protected abstract fun latestUpdatesParse(response: Response): MangasPage

    protected open fun mangaDetailsRequest(manga: SManga): Request =
        Request.Builder().url(baseUrl + manga.url).headers(headers).build()
    protected abstract fun mangaDetailsParse(response: Response): SManga

    protected open fun chapterListRequest(manga: SManga): Request =
        Request.Builder().url(baseUrl + manga.url).headers(headers).build()
    protected abstract fun chapterListParse(response: Response): List<SChapter>

    protected open fun pageListRequest(chapter: SChapter): Request =
        Request.Builder().url(baseUrl + chapter.url).headers(headers).build()
    protected abstract fun pageListParse(response: Response): List<Page>

    protected open fun imageUrlRequest(page: Page): Request =
        Request.Builder().url(page.url).headers(headers).build()
    protected abstract fun imageUrlParse(response: Response): String

    override fun fetchPopularManga(page: Int): Observable<MangasPage> =
        Observable.fromCallable {
            client.newCall(popularMangaRequest(page)).execute().use { popularMangaParse(it) }
        }

    override fun fetchSearchManga(page: Int, query: String, filters: FilterList): Observable<MangasPage> =
        Observable.fromCallable {
            client.newCall(searchMangaRequest(page, query, filters)).execute().use { searchMangaParse(it) }
        }

    override fun fetchLatestUpdates(page: Int): Observable<MangasPage> =
        Observable.fromCallable {
            client.newCall(latestUpdatesRequest(page)).execute().use { latestUpdatesParse(it) }
        }

    override fun fetchMangaDetails(manga: SManga): Observable<SManga> =
        Observable.fromCallable {
            client.newCall(mangaDetailsRequest(manga)).execute().use { mangaDetailsParse(it) }
        }

    override fun fetchChapterList(manga: SManga): Observable<List<SChapter>> =
        Observable.fromCallable {
            client.newCall(chapterListRequest(manga)).execute().use { chapterListParse(it) }
        }

    override fun fetchPageList(chapter: SChapter): Observable<List<Page>> =
        Observable.fromCallable {
            val pages = client.newCall(pageListRequest(chapter)).execute().use { pageListParse(it) }
            pages.map { p ->
                if (p.imageUrl.isNullOrEmpty() && p.url.isNotEmpty()) {
                    val resolved = client.newCall(imageUrlRequest(p)).execute().use { imageUrlParse(it) }
                    Page(p.index, p.url, resolved)
                } else {
                    p
                }
            }
        }
}

abstract class ParsedHttpSource : HttpSource() {
    protected abstract fun popularMangaSelector(): String
    protected abstract fun popularMangaFromElement(element: Element): SManga
    protected abstract fun popularMangaNextPageSelector(): String?

    override fun popularMangaParse(response: Response): MangasPage {
        val doc = response.asJsoup()
        val mangas = doc.select(popularMangaSelector()).map { popularMangaFromElement(it) }
        val hasNext = popularMangaNextPageSelector()?.let { doc.select(it).first() != null } ?: false
        return MangasPage(mangas, hasNext)
    }

    protected abstract fun searchMangaSelector(): String
    protected abstract fun searchMangaFromElement(element: Element): SManga
    protected abstract fun searchMangaNextPageSelector(): String?

    override fun searchMangaParse(response: Response): MangasPage {
        val doc = response.asJsoup()
        val mangas = doc.select(searchMangaSelector()).map { searchMangaFromElement(it) }
        val hasNext = searchMangaNextPageSelector()?.let { doc.select(it).first() != null } ?: false
        return MangasPage(mangas, hasNext)
    }

    protected abstract fun latestUpdatesSelector(): String
    protected abstract fun latestUpdatesFromElement(element: Element): SManga
    protected abstract fun latestUpdatesNextPageSelector(): String?

    override fun latestUpdatesParse(response: Response): MangasPage {
        val doc = response.asJsoup()
        val mangas = doc.select(latestUpdatesSelector()).map { latestUpdatesFromElement(it) }
        val hasNext = latestUpdatesNextPageSelector()?.let { doc.select(it).first() != null } ?: false
        return MangasPage(mangas, hasNext)
    }

    protected abstract fun mangaDetailsParse(document: Document): SManga
    override fun mangaDetailsParse(response: Response): SManga = mangaDetailsParse(response.asJsoup())

    protected abstract fun chapterListSelector(): String
    protected abstract fun chapterFromElement(element: Element): SChapter
    override fun chapterListParse(response: Response): List<SChapter> =
        response.asJsoup().select(chapterListSelector()).map { chapterFromElement(it) }

    protected abstract fun pageListParse(document: Document): List<Page>
    override fun pageListParse(response: Response): List<Page> = pageListParse(response.asJsoup())

    protected abstract fun imageUrlParse(document: Document): String
    override fun imageUrlParse(response: Response): String = imageUrlParse(response.asJsoup())
}

fun Response.asJsoup(html: String? = null): Document {
    return Jsoup.parse(html ?: body!!.string(), request.url.toString())
}
