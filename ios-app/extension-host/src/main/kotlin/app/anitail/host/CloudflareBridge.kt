package app.anitail.host

/**
 * JNI bridge from the embedded JVM to Swift's WKWebView Cloudflare solver.
 *
 * `nativeSolveChallenge` is registered from C (`JVMBridge.c`) via `RegisterNatives`
 * after `JNI_CreateJavaVM` succeeds. It blocks the calling OkHttp thread while Swift
 * presents a WKWebView sheet on the main thread, returning a JSON payload with
 * `{ "ok": true, "userAgent": "...", "cookies": [...] }`.
 */
object CloudflareBridge {
    @JvmStatic
    external fun nativeSolveChallenge(url: String, userAgent: String): String?

    fun solveChallenge(url: String, userAgent: String): String? {
        return try {
            println("[CloudflareBridge] Requesting WKWebView solve for $url")
            nativeSolveChallenge(url, userAgent)
        } catch (e: UnsatisfiedLinkError) {
            System.err.println("[CloudflareBridge] Native Cloudflare solver not registered: ${e.message}")
            null
        } catch (t: Throwable) {
            System.err.println("[CloudflareBridge] Native Cloudflare solver threw ${t.javaClass.simpleName}: ${t.message}")
            null
        }
    }
}
