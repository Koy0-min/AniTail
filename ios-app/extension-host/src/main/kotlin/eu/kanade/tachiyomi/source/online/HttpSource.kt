package eu.kanade.tachiyomi.source.online

import eu.kanade.tachiyomi.network.GET
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.network.asObservableSuccess
import eu.kanade.tachiyomi.source.CatalogueSource
import eu.kanade.tachiyomi.source.model.FilterList
import eu.kanade.tachiyomi.source.model.MangasPage
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.util.asJsoup
import okhttp3.Headers
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import org.jsoup.nodes.Document
import org.jsoup.nodes.Element
import rx.Observable
import uy.kohesive.injekt.injectLazy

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

    override fun toString(): String = "$name (${lang.uppercase()})"

    protected abstract fun popularMangaRequest(page: Int): Request
    protected abstract fun popularMangaParse(response: Response): MangasPage

    protected abstract fun searchMangaRequest(page: Int, query: String, filters: FilterList): Request
    protected abstract fun searchMangaParse(response: Response): MangasPage

    protected abstract fun latestUpdatesRequest(page: Int): Request
    protected abstract fun latestUpdatesParse(response: Response): MangasPage

    open fun getMangaUrl(manga: SManga): String = mangaDetailsRequest(manga).url.toString()

    protected open fun mangaDetailsRequest(manga: SManga): Request =
        GET(baseUrl + manga.url, headers)

    protected abstract fun mangaDetailsParse(response: Response): SManga

    open fun getChapterUrl(chapter: SChapter): String = baseUrl + chapter.url

    protected open fun chapterListRequest(manga: SManga): Request =
        GET(baseUrl + manga.url, headers)

    protected abstract fun chapterListParse(response: Response): List<SChapter>

    protected open fun pageListRequest(chapter: SChapter): Request =
        GET(baseUrl + chapter.url, headers)

    protected abstract fun pageListParse(response: Response): List<Page>

    protected open fun imageUrlRequest(page: Page): Request = GET(page.url, headers)
    protected abstract fun imageUrlParse(response: Response): String

    protected open fun imageRequest(page: Page): Request = GET(page.imageUrl!!, headers)

    override fun fetchPopularManga(page: Int): Observable<MangasPage> =
        client.newCall(popularMangaRequest(page))
            .asObservableSuccess()
            .map { response -> response.use { popularMangaParse(it) } }

    override fun fetchSearchManga(page: Int, query: String, filters: FilterList): Observable<MangasPage> =
        client.newCall(searchMangaRequest(page, query, filters))
            .asObservableSuccess()
            .map { response -> response.use { searchMangaParse(it) } }

    override fun fetchLatestUpdates(page: Int): Observable<MangasPage> =
        client.newCall(latestUpdatesRequest(page))
            .asObservableSuccess()
            .map { response -> response.use { latestUpdatesParse(it) } }

    override fun fetchMangaDetails(manga: SManga): Observable<SManga> =
        client.newCall(mangaDetailsRequest(manga))
            .asObservableSuccess()
            .map { response -> response.use { mangaDetailsParse(it).apply { initialized = true } } }

    override fun fetchChapterList(manga: SManga): Observable<List<SChapter>> =
        client.newCall(chapterListRequest(manga))
            .asObservableSuccess()
            .map { response -> response.use { chapterListParse(it) } }

    override fun fetchPageList(chapter: SChapter): Observable<List<Page>> =
        client.newCall(pageListRequest(chapter))
            .asObservableSuccess()
            .map { response ->
                val pages = response.use { pageListParse(it) }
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
