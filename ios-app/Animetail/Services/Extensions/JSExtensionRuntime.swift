import Foundation
import JavaScriptCore

enum ExtensionRuntimeError: LocalizedError {
    case contextCreationFailed
    case scriptException(String)
    case missingFunction(String)
    case invalidReturnValue(String)
    case timeout(String)
    case noStreamFound

    var errorDescription: String? {
        switch self {
        case .contextCreationFailed:
            return "Could not initialize the JavaScript runtime."
        case .scriptException(let message):
            return "Extension script error: \(message)"
        case .missingFunction(let name):
            return "Extension does not define `\(name)`."
        case .invalidReturnValue(let detail):
            return "Unexpected response from extension: \(detail)"
        case .timeout(let name):
            return "Extension timed out while running `\(name)`."
        case .noStreamFound:
            return "Extension did not return a playable stream URL."
        }
    }
}

/// Evaluates Sora-compatible JavaScript extension modules inside Apple's
/// built-in `JavaScriptCore` engine, providing `fetch` / `fetchv2`, `atob`,
/// and `btoa` bridges backed by `URLSession`.
final class JSExtensionRuntime {
    private let timeoutSeconds: TimeInterval = 25

    // MARK: - Public API

    func search(module: ExtensionModule, keyword: String) async throws -> [ExtensionSearchResult] {
        let raw = try await invoke(
            script: module.scriptSource,
            functionName: "searchResults",
            arguments: [keyword],
            baseURL: module.baseUrl
        )
        return try decodeArray(ExtensionSearchResult.self, from: raw)
    }

    func episodes(module: ExtensionModule, showHref: String) async throws -> [ExtensionEpisode] {
        let raw = try await invoke(
            script: module.scriptSource,
            functionName: "extractEpisodes",
            arguments: [showHref],
            baseURL: module.baseUrl
        )
        let list = try decodeArray(ExtensionEpisode.self, from: raw)
        return list.sorted { $0.number < $1.number }
    }

    func extractStreams(module: ExtensionModule, episodeHref: String) async throws -> [StreamSource] {
        let raw = try await invoke(
            script: module.scriptSource,
            functionName: "extractStreamUrl",
            arguments: [episodeHref],
            baseURL: module.baseUrl
        )
        let sources = parseStreamSources(from: raw, defaultReferer: module.baseUrl)
        guard !sources.isEmpty else {
            throw ExtensionRuntimeError.noStreamFound
        }
        return sources
    }

    // MARK: - Manga Extension API

    /// Browses a manga/catalog extension without a search term, trying common
    /// entry points (`popular`, `latest`, `getPopular`, or fallback `searchResults`).
    func browse(module: ExtensionModule, page: Int = 1) async throws -> [ExtensionSearchResult] {
        let candidates: [(String, [String])] = [
            ("popular", [String(page)]),
            ("getPopular", [String(page)]),
            ("latest", [String(page)]),
            ("getLatest", [String(page)]),
            ("searchResults", ["a"]),
        ]
        var lastError: Error?
        for (fnName, args) in candidates {
            do {
                let raw = try await invoke(
                    script: module.scriptSource,
                    functionName: fnName,
                    arguments: args,
                    baseURL: module.baseUrl
                )
                let results = try decodeArray(ExtensionSearchResult.self, from: raw)
                if !results.isEmpty {
                    return results
                }
            } catch ExtensionRuntimeError.missingFunction {
                continue
            } catch {
                lastError = error
            }
        }
        if let lastError {
            throw lastError
        }
        return []
    }

    /// Loads manga chapters from a JS extension, trying `extractChapters` first
    /// and falling back to `extractEpisodes` (used by Sora-format manga modules).
    func chapters(module: ExtensionModule, mangaHref: String) async throws -> [MangaChapter] {
        let fnNames = ["extractChapters", "getChapters", "extractEpisodes"]
        var lastError: Error?
        for fnName in fnNames {
            do {
                let raw = try await invoke(
                    script: module.scriptSource,
                    functionName: fnName,
                    arguments: [mangaHref],
                    baseURL: module.baseUrl
                )
                let list = try decodeArray(MangaChapter.self, from: raw)
                return list.sorted { $0.number < $1.number }
            } catch ExtensionRuntimeError.missingFunction {
                continue
            } catch {
                lastError = error
            }
        }
        throw lastError ?? ExtensionRuntimeError.missingFunction("extractChapters")
    }

    /// Resolves ordered page image URLs for a manga chapter, trying
    /// `extractPages`, `extractImages`, and `extractStreamUrl`.
    func pages(module: ExtensionModule, chapterHref: String) async throws -> [MangaPage] {
        let fnNames = ["extractPages", "getPages", "extractImages", "extractStreamUrl"]
        var lastError: Error?
        for fnName in fnNames {
            do {
                let raw = try await invoke(
                    script: module.scriptSource,
                    functionName: fnName,
                    arguments: [chapterHref],
                    baseURL: module.baseUrl
                )
                let parsed = parseMangaPages(from: raw, defaultReferer: module.baseUrl)
                if !parsed.isEmpty {
                    return parsed
                }
            } catch ExtensionRuntimeError.missingFunction {
                continue
            } catch {
                lastError = error
            }
        }
        throw lastError ?? ExtensionRuntimeError.invalidReturnValue("No page images returned by extension.")
    }

    private func parseMangaPages(from raw: String, defaultReferer: String?) -> [MangaPage] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return [] }

        var defaultHeaders: [String: String] = [:]
        if let defaultReferer, !defaultReferer.isEmpty {
            defaultHeaders["Referer"] = defaultReferer
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        var items: [Any] = []
        if let arr = json as? [Any] {
            items = arr
        } else if let dict = json as? [String: Any] {
            if let customHeaders = dict["headers"] as? [String: Any] {
                for (k, v) in customHeaders {
                    defaultHeaders[k] = String(describing: v)
                }
            }
            items = (dict["pages"] as? [Any])
                ?? (dict["images"] as? [Any])
                ?? (dict["streams"] as? [Any])
                ?? []
        }

        var pages: [MangaPage] = []
        for (idx, item) in items.enumerated() {
            if let urlStr = item as? String, let url = URL(string: urlStr) {
                pages.append(MangaPage(index: idx, url: url, headers: defaultHeaders))
            } else if let dict = item as? [String: Any] {
                var headers = defaultHeaders
                if let custom = dict["headers"] as? [String: Any] {
                    for (k, v) in custom {
                        headers[k] = String(describing: v)
                    }
                }
                let urlStr = (dict["url"] as? String)
                    ?? (dict["image"] as? String)
                    ?? (dict["img"] as? String)
                    ?? (dict["src"] as? String)
                if let urlStr, let url = URL(string: urlStr) {
                    pages.append(MangaPage(index: idx, url: url, headers: headers))
                }
            }
        }
        return pages
    }

    // MARK: - JS Execution

    private func invoke(
        script: String,
        functionName: String,
        arguments: [String],
        baseURL: String?
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                self.runOnBackgroundThread(
                    script: script,
                    functionName: functionName,
                    arguments: arguments,
                    baseURL: baseURL,
                    continuation: continuation
                )
            }
        }
    }

    private func runOnBackgroundThread(
        script: String,
        functionName: String,
        arguments: [String],
        baseURL: String?,
        continuation: CheckedContinuation<String, Error>
    ) {
        guard let vm = JSVirtualMachine(), let context = JSContext(virtualMachine: vm) else {
            continuation.resume(throwing: ExtensionRuntimeError.contextCreationFailed)
            return
        }

        let lock = NSLock()
        var resumed = false
        func finish(_ result: Result<String, Error>) {
            lock.lock()
            defer { lock.unlock() }
            guard !resumed else { return }
            resumed = true
            continuation.resume(with: result)
        }

        var lastException: String?
        context.exceptionHandler = { _, exception in
            lastException = exception?.toString() ?? "Unknown JavaScript exception"
        }

        installBridge(in: context, defaultReferer: baseURL)

        context.evaluateScript(script)
        if let err = lastException {
            finish(.failure(ExtensionRuntimeError.scriptException(err)))
            return
        }

        guard let fn = context.objectForKeyedSubscript(functionName), !fn.isUndefined else {
            finish(.failure(ExtensionRuntimeError.missingFunction(functionName)))
            return
        }

        // Set up Promise resolution callbacks for asyncJS modules.
        let resolveBlock: @convention(block) (JSValue) -> Void = { value in
            let text = Self.stringify(value)
            finish(.success(text))
        }
        let rejectBlock: @convention(block) (JSValue) -> Void = { error in
            finish(.failure(ExtensionRuntimeError.scriptException(error.toString() ?? "Rejected promise")))
        }
        context.setObject(resolveBlock, forKeyedSubscript: "__animetailResolve" as NSString)
        context.setObject(rejectBlock, forKeyedSubscript: "__animetailReject" as NSString)

        let returnValue = fn.call(withArguments: arguments)
        if let err = lastException {
            finish(.failure(ExtensionRuntimeError.scriptException(err)))
            return
        }

        guard let returnValue, !returnValue.isUndefined, !returnValue.isNull else {
            finish(.failure(ExtensionRuntimeError.invalidReturnValue("Empty result")))
            return
        }

        // Detect Promises (`.then` function present) and await them via callbacks.
        if returnValue.isObject,
           let thenFn = returnValue.objectForKeyedSubscript("then"),
           !thenFn.isUndefined,
           !thenFn.isNull {
            context.setObject(returnValue, forKeyedSubscript: "__animetailPending" as NSString)
            context.evaluateScript(
                "__animetailPending.then(function(r){ __animetailResolve(r); }, function(e){ __animetailReject(e); });"
            )
            // Keep the VM alive until resolved or timed out.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds) {
                finish(.failure(ExtensionRuntimeError.timeout(functionName)))
            }
        } else {
            finish(.success(Self.stringify(returnValue)))
        }
    }

    // MARK: - Native Bridge (`fetchv2`, `fetch`, `atob`, `btoa`, `console`)

    private func installBridge(in context: JSContext, defaultReferer: String?) {
        // Synchronous network helper wrapped by JS Promise-based `fetch` / `fetchv2`.
        let nativeFetch: @convention(block) (String, [String: Any]?, String?, String?) -> [String: Any] = {
            urlString, headersDict, method, body in
            Self.performSyncRequest(
                urlString: urlString,
                headersDict: headersDict,
                method: method,
                body: body,
                defaultReferer: defaultReferer
            )
        }
        context.setObject(nativeFetch, forKeyedSubscript: "__animetailNativeFetch" as NSString)

        let atobBlock: @convention(block) (String) -> String = { input in
            let padded = input.padding(
                toLength: ((input.count + 3) / 4) * 4,
                withPad: "=",
                startingAt: 0
            )
            guard let data = Data(base64Encoded: padded, options: .ignoreUnknownCharacters),
                  let str = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
            else { return "" }
            return str
        }
        let btoaBlock: @convention(block) (String) -> String = { input in
            Data(input.utf8).base64EncodedString()
        }
        let logBlock: @convention(block) (String) -> Void = { message in
            print("[AnimetailJS] \(message)")
        }
        context.setObject(atobBlock, forKeyedSubscript: "atob" as NSString)
        context.setObject(btoaBlock, forKeyedSubscript: "btoa" as NSString)
        context.setObject(logBlock, forKeyedSubscript: "__animetailLog" as NSString)

        // Provide both Sora's `fetchv2(url, headers, method, body)` and standard `fetch(url, options)`.
        context.evaluateScript(
            """
            var console = {
              log: function() { __animetailLog(Array.prototype.slice.call(arguments).join(' ')); },
              warn: function() { __animetailLog(Array.prototype.slice.call(arguments).join(' ')); },
              error: function() { __animetailLog(Array.prototype.slice.call(arguments).join(' ')); }
            };

            function __wrapResponse(raw) {
              return {
                ok: raw.status >= 200 && raw.status < 300,
                status: raw.status || 0,
                url: raw.url || "",
                headers: raw.headers || {},
                _data: raw.body || "",
                text: function() { return Promise.resolve(raw.body || ""); },
                json: function() {
                  try { return Promise.resolve(JSON.parse(raw.body || "null")); }
                  catch (e) { return Promise.reject(e); }
                }
              };
            }

            function fetchv2(url, headers, method, body) {
              return new Promise(function(resolve, reject) {
                try {
                  var raw = __animetailNativeFetch(
                    String(url),
                    headers || {},
                    method || "GET",
                    body != null ? (typeof body === "string" ? body : JSON.stringify(body)) : null
                  );
                  if (raw.error) { reject(new Error(raw.error)); return; }
                  resolve(__wrapResponse(raw));
                } catch (e) {
                  reject(e);
                }
              });
            }

            function fetch(url, init) {
              var opts = init || {};
              var headers = opts.headers || (typeof init === "object" && !opts.method && !opts.body ? init : {});
              return fetchv2(url, headers, opts.method || "GET", opts.body || null);
            }
            """
        )
    }

    private static func performSyncRequest(
        urlString: String,
        headersDict: [String: Any]?,
        method: String?,
        body: String?,
        defaultReferer: String?
    ) -> [String: Any] {
        guard let url = URL(string: urlString) else {
            return ["status": 0, "body": "", "error": "Invalid URL: \(urlString)"]
        }

        var request = URLRequest(url: url)
        request.httpMethod = (method?.isEmpty == false ? method : "GET")?.uppercased()
        request.timeoutInterval = 20
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        if let defaultReferer, !defaultReferer.isEmpty {
            request.setValue(defaultReferer, forHTTPHeaderField: "Referer")
        }
        if let headersDict {
            for (key, value) in headersDict {
                request.setValue(String(describing: value), forHTTPHeaderField: key)
            }
        }
        if let body, !body.isEmpty, request.httpMethod != "GET", request.httpMethod != "HEAD" {
            request.httpBody = body.data(using: .utf8)
        }

        let semaphore = DispatchSemaphore(value: 0)
        var result: [String: Any] = ["status": 0, "body": ""]

        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            defer { semaphore.signal() }
            if let error {
                result = ["status": 0, "body": "", "error": error.localizedDescription]
                return
            }
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            let text = data.flatMap { String(data: $0, encoding: .utf8) ?? String(data: $0, encoding: .isoLatin1) } ?? ""
            var responseHeaders: [String: String] = [:]
            if let all = http?.allHeaderFields {
                for (k, v) in all {
                    responseHeaders[String(describing: k).lowercased()] = String(describing: v)
                }
            }
            result = [
                "status": status,
                "url": response?.url?.absoluteString ?? urlString,
                "headers": responseHeaders,
                "body": text,
            ]
        }
        task.resume()
        _ = semaphore.wait(timeout: .now() + 22)
        return result
    }

    // MARK: - Parsing helpers

    private static func stringify(_ value: JSValue) -> String {
        if value.isString {
            return value.toString() ?? ""
        }
        if let obj = value.toObject(),
           JSONSerialization.isValidJSONObject(obj),
           let data = try? JSONSerialization.data(withJSONObject: obj),
           let json = String(data: data, encoding: .utf8) {
            return json
        }
        return value.toString() ?? ""
    }

    private func decodeArray<T: Decodable>(_ type: T.Type, from raw: String) throws -> [T] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return []
        }
        do {
            return try JSONDecoder().decode([T].self, from: data)
        } catch {
            throw ExtensionRuntimeError.invalidReturnValue(error.localizedDescription)
        }
    }

    /// Parses Sora `extractStreamUrl` outputs, which can be a raw URL string,
    /// `{ stream, subtitles, headers }`, `{ streams: [{ streamUrl, title, headers }] }`,
    /// or a JSON array of URLs/objects.
    private func parseStreamSources(from raw: String, defaultReferer: String?) -> [StreamSource] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var defaultHeaders: [String: String] = [:]
        if let defaultReferer, !defaultReferer.isEmpty {
            defaultHeaders["Referer"] = defaultReferer
        }

        // Case 1: plain URL string (e.g. "https://.../master.m3u8")
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"),
           let url = URL(string: trimmed) {
            return [StreamSource(url: url, headers: defaultHeaders)]
        }

        guard let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data)
        else {
            return []
        }

        if let dict = json as? [String: Any] {
            return extractFromDict(dict, defaultHeaders: defaultHeaders)
        }
        if let array = json as? [Any] {
            return array.flatMap { item -> [StreamSource] in
                if let urlStr = item as? String, let url = URL(string: urlStr) {
                    return [StreamSource(url: url, headers: defaultHeaders)]
                }
                if let dict = item as? [String: Any] {
                    return extractFromDict(dict, defaultHeaders: defaultHeaders)
                }
                return []
            }
        }
        return []
    }

    private func extractFromDict(
        _ dict: [String: Any],
        defaultHeaders: [String: String]
    ) -> [StreamSource] {
        var headers = defaultHeaders
        if let customHeaders = dict["headers"] as? [String: Any] {
            for (k, v) in customHeaders {
                headers[k] = String(describing: v)
            }
        }
        let subtitleURL = (dict["subtitles"] as? String).flatMap { URL(string: $0) }
            ?? (dict["subtitle"] as? String).flatMap { URL(string: $0) }

        var results: [StreamSource] = []

        if let streams = dict["streams"] as? [Any] {
            for item in streams {
                if let urlStr = item as? String, let url = URL(string: urlStr) {
                    results.append(StreamSource(url: url, headers: headers, subtitleURL: subtitleURL))
                } else if let streamDict = item as? [String: Any] {
                    results.append(contentsOf: extractFromDict(streamDict, defaultHeaders: headers))
                }
            }
        }

        let singleKeys = ["stream", "streamUrl", "url", "file", "src"]
        for key in singleKeys {
            if let urlStr = dict[key] as? String,
               urlStr.hasPrefix("http"),
               let url = URL(string: urlStr) {
                let quality = (dict["title"] as? String) ?? (dict["quality"] as? String)
                results.append(
                    StreamSource(
                        url: url,
                        headers: headers,
                        subtitleURL: subtitleURL,
                        quality: quality
                    )
                )
                break
            }
        }

        return results
    }
}
