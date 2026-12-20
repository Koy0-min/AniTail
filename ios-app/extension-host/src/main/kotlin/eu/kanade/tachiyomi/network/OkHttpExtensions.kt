package eu.kanade.tachiyomi.network

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.json.Json
import okhttp3.Call
import okhttp3.Response
import rx.Observable

fun Call.asObservable(): Observable<Response> = Observable.fromCallable { execute() }

fun Call.asObservableSuccess(): Observable<Response> = Observable.fromCallable {
    val resp = execute()
    if (!resp.isSuccessful) {
        resp.close()
        throw IllegalStateException("HTTP error ${resp.code}")
    }
    resp
}

suspend fun Call.await(): Response = withContext(Dispatchers.IO) { execute() }

suspend fun Call.awaitSuccess(): Response = withContext(Dispatchers.IO) {
    val resp = execute()
    if (!resp.isSuccessful) {
        resp.close()
        throw IllegalStateException("HTTP error ${resp.code}")
    }
    resp
}

inline fun <reified T> Response.parseAs(json: Json): T = use {
    json.decodeFromString(it.body!!.string())
}
