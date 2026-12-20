package eu.kanade.tachiyomi.animesource

import androidx.preference.PreferenceScreen
import eu.kanade.tachiyomi.animesource.model.AnimeFilterList
import eu.kanade.tachiyomi.animesource.model.AnimesPage
import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.animesource.model.SEpisode
import eu.kanade.tachiyomi.animesource.model.Video
import rx.Observable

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

interface ConfigurableAnimeSource : AnimeSource {
    fun setupPreferenceScreen(screen: PreferenceScreen) {}
}
