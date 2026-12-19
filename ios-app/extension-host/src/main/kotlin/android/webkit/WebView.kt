package android.webkit

import android.content.Context

open class WebSettings {
    var javaScriptEnabled: Boolean = true
    var domStorageEnabled: Boolean = true
    var userAgentString: String =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1"
    var blockNetworkImage: Boolean = false
    var databaseEnabled: Boolean = true
}

open class WebResourceRequest(
    val url: android.net.Uri = android.net.Uri.parse(""),
    val requestHeaders: Map<String, String> = emptyMap(),
)

open class WebResourceResponse(
    val mimeType: String? = null,
    val encoding: String? = null,
    val data: java.io.InputStream? = null,
)

open class WebViewClient {
    open fun onPageFinished(view: WebView?, url: String?) {}
    open fun shouldInterceptRequest(view: WebView?, request: WebResourceRequest?): WebResourceResponse? = null
    open fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean = false
}

open class ValueCallback<T> {
    open fun onReceiveValue(value: T) {}
}

/**
 * Headless WebView stub for iOS JVM host.
 * Extensions that only use WebView for User-Agent or cookie reading continue
 * cleanly; extensions requiring interactive JS execution fall back gracefully.
 */
open class WebView(val context: Context) {
    val settings: WebSettings = WebSettings()
    var webViewClient: WebViewClient = WebViewClient()

    fun loadUrl(url: String) {
        webViewClient.onPageFinished(this, url)
    }

    fun loadUrl(url: String, additionalHttpHeaders: Map<String, String>) {
        webViewClient.onPageFinished(this, url)
    }

    fun evaluateJavascript(script: String, resultCallback: ValueCallback<String>?) {
        resultCallback?.onReceiveValue("null")
    }

    fun stopLoading() {}
    fun destroy() {}
}

open class CookieManager private constructor() {
    private val cookies = mutableMapOf<String, String>()

    fun getCookie(url: String): String = cookies[url] ?: ""
    fun setCookie(url: String, value: String) {
        cookies[url] = value
    }

    companion object {
        private val instance = CookieManager()
        @JvmStatic fun getInstance(): CookieManager = instance
    }
}
