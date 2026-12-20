//
//  NuvioRuntime.swift
//  Bluebox
//
//  Executes Nuvio local JavaScript scraper plugins inside Apple's native
//  JavaScriptCore sandbox (macOS, iOS, tvOS). Provides CommonJS `module.exports`,
//  async `fetch`, `atob`/`btoa`, `URL`, `URLSearchParams`, and `require()` shims
//  for `cheerio` / `cheerio-without-node-native`, `axios`, and `crypto-js`.
//

import CommonCrypto
import CryptoKit
import Domain
import Foundation
@preconcurrency import JavaScriptCore

/// Executes Nuvio JS scraper plugins and converts their results into `AddonRelease`s.
public actor NuvioRuntime {
    private struct CachedScript {
        let source: String
        let fetchedAt: Date
    }

    private let client: AddonClient
    private let session: URLSession
    private var scriptCache: [URL: CachedScript] = [:]
    private static let scriptTTL: TimeInterval = 30 * 60
    private static let maxFetchBytes = 4 << 20

    private static let isolated: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: Redirects(), delegateQueue: nil)
    }()

    private static func allowed(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), host.contains("."), !host.contains(":"),
              !host.hasSuffix("."), !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              host.last?.isLetter == true, url.user == nil, url.password == nil else { return false }
        return url.scheme == "https" || url.scheme == "http"
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(request.url.map(NuvioRuntime.allowed) == true ? request : nil)
        }
    }

    public init(client: AddonClient = AddonClient(), session: URLSession? = nil) {
        self.client = client
        self.session = session ?? Self.isolated
    }

    /// Runs all enabled scrapers across `repositories` for a TMDB movie or episode.
    public func fetchStreams(
        repositories: [NuvioPluginRepository],
        tmdbID: Int,
        mediaType: String,
        season: Int? = nil,
        episode: Int? = nil,
        timeout: TimeInterval = 12
    ) async -> [AddonRelease] {
        var jobs: [(repo: NuvioPluginRepository, scraper: NuvioScraperInfo, scriptURL: URL)] = []
        for repo in repositories where repo.isEnabled {
            guard let manifestURL = URL(string: repo.manifestURL) else { continue }
            for scraper in repo.enabledScrapers where scraper.supports(mediaType: mediaType) {
                if let url = scraper.scriptURL(relativeTo: manifestURL) {
                    jobs.append((repo, scraper, url))
                }
            }
        }
        guard !jobs.isEmpty else { return [] }

        return await withTaskGroup(of: [AddonRelease].self) { group in
            for job in jobs {
                group.addTask {
                    guard let source = try? await self.loadScript(url: job.scriptURL, timeout: min(timeout, 8)) else {
                        return []
                    }
                    let raw = await Self.execute(
                        script: source,
                        tmdbID: String(tmdbID),
                        mediaType: mediaType == "series" ? "tv" : mediaType,
                        season: season,
                        episode: episode,
                        scraperID: job.scraper.id,
                        scraperName: job.scraper.name,
                        session: self.session,
                        timeout: timeout
                    )
                    return raw
                }
            }
            var all: [AddonRelease] = []
            for await list in group { all.append(contentsOf: list) }
            return all
        }
    }

    private func loadScript(url: URL, timeout: TimeInterval) async throws -> String {
        if let hit = scriptCache[url], Date().timeIntervalSince(hit.fetchedAt) < Self.scriptTTL {
            return hit.source
        }
        let source = try await client.nuvioScript(url: url, timeout: timeout)
        scriptCache[url] = CachedScript(source: source, fetchedAt: Date())
        return source
    }

    /// Runs one Nuvio CommonJS scraper script in an isolated `JSContext` and awaits its Promise.
    public static func execute(
        script: String,
        tmdbID: String,
        mediaType: String,
        season: Int?,
        episode: Int?,
        scraperID: String,
        scraperName: String,
        session: URLSession? = nil,
        timeout: TimeInterval = 12
    ) async -> [AddonRelease] {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "app.bluebox.nuvio.\(scraperID)", qos: .userInitiated)
            let gate = OnceGate()

            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler {
                if gate.claim() {
                    timer.cancel()
                    continuation.resume(returning: [])
                }
            }
            timer.resume()

            queue.async {
                guard let vm = JSVirtualMachine(), let ctx = JSContext(virtualMachine: vm) else {
                    if gate.claim() { timer.cancel(); continuation.resume(returning: []) }
                    return
                }
                ctx.exceptionHandler = { _, _ in
                    Log.sources.notice("Nuvio script exception")
                }

                installBridges(in: ctx, queue: queue, session: session ?? Self.isolated, gate: gate)
                ctx.evaluateScript(Self.runtimePrelude)

                // Execute the scraper as a CommonJS module.
                let wrapped = """
                (function() {
                  var module = { exports: {} };
                  var exports = module.exports;
                  \(script)
                  return module.exports;
                })();
                """
                guard let exports = ctx.evaluateScript(wrapped) else {
                    if gate.claim() { timer.cancel(); continuation.resume(returning: []) }
                    return
                }

                let fn = exports.objectForKeyedSubscript("getStreams")
                    ?? exports.objectForKeyedSubscript("default")?.objectForKeyedSubscript("getStreams")
                    ?? ctx.objectForKeyedSubscript("getStreams")
                guard let fn, !fn.isUndefined, !fn.isNull else {
                    if gate.claim() { timer.cancel(); continuation.resume(returning: []) }
                    return
                }

                let finishBlock: @convention(block) (JSValue) -> Void = { result in
                    let releases = Self.parseResults(result, scraperID: scraperID, scraperName: scraperName)
                    if gate.claim() {
                        timer.cancel()
                        continuation.resume(returning: releases)
                    }
                }
                let failBlock: @convention(block) (JSValue) -> Void = { _ in
                    Log.sources.notice("Nuvio script rejected the request")
                    if gate.claim() {
                        timer.cancel()
                        continuation.resume(returning: [])
                    }
                }
                ctx.setObject(finishBlock, forKeyedSubscript: "__bbResolve" as NSString)
                ctx.setObject(failBlock, forKeyedSubscript: "__bbReject" as NSString)
                ctx.setObject(fn, forKeyedSubscript: "__bbGetStreams" as NSString)

                let sArg = season.map(String.init) ?? "null"
                let eArg = episode.map(String.init) ?? "null"
                let invoke = """
                Promise.resolve()
                  .then(function() { return __bbGetStreams(\(Self.jsString(tmdbID)), \(Self.jsString(mediaType)), \(sArg), \(eArg)); })
                  .then(function(res) { __bbResolve(res); })
                  .catch(function(err) { __bbReject(err && err.message ? err.message : String(err)); });
                """
                ctx.evaluateScript(invoke)
            }
        }
    }

    // MARK: Native Bridges

    private static func installBridges(in ctx: JSContext, queue: DispatchQueue, session: URLSession, gate: OnceGate) {
        // console.log / warn / error
        let logBlock: @convention(block) (String) -> Void = { _ in }
        ctx.setObject(logBlock, forKeyedSubscript: "__bbLog" as NSString)

        // Base64 atob / btoa
        let atobBlock: @convention(block) (String) -> String = { input in
            var padded = input.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while padded.count % 4 != 0 { padded.append("=") }
            guard let data = Data(base64Encoded: padded) else { return "" }
            return String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
        }
        let btoaBlock: @convention(block) (String) -> String = { input in
            let data = input.data(using: .isoLatin1) ?? Data(input.utf8)
            return data.base64EncodedString()
        }
        ctx.setObject(atobBlock, forKeyedSubscript: "atob" as NSString)
        ctx.setObject(btoaBlock, forKeyedSubscript: "btoa" as NSString)

        // setTimeout / clearTimeout
        let timers = TimerBox()
        let setTimeoutBlock: @convention(block) (JSValue, Double) -> Int = { callback, ms in
            guard !gate.finished, ms.isFinite else { return 0 }
            let id = timers.nextID()
            let delay = max(0, min(ms, 10_000)) / 1000.0
            let item = DispatchWorkItem {
                timers.remove(id)
                guard !gate.finished else { return }
                _ = callback.call(withArguments: [])
            }
            timers.store(id, item)
            queue.asyncAfter(deadline: .now() + delay, execute: item)
            return id
        }
        let clearTimeoutBlock: @convention(block) (Int) -> Void = { id in
            timers.cancel(id)
        }
        ctx.setObject(setTimeoutBlock, forKeyedSubscript: "setTimeout" as NSString)
        ctx.setObject(clearTimeoutBlock, forKeyedSubscript: "clearTimeout" as NSString)

        // Native async fetch bridge
        let fetchBlock: @convention(block) (String, JSValue, JSValue, JSValue) -> Void = { urlString, options, onSuccess, onError in
            guard !gate.finished, let url = URL(string: urlString), Self.allowed(url) else {
                queue.async { _ = onError.call(withArguments: ["Invalid URL: \(urlString)"]) }
                return
            }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            req.httpMethod = "GET"
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
            if !options.isUndefined && !options.isNull {
                if let method = options.objectForKeyedSubscript("method")?.toString(),
                   !method.isEmpty, method != "undefined" {
                    req.httpMethod = method.uppercased()
                }
                if let headersObj = options.objectForKeyedSubscript("headers"),
                   let dict = headersObj.toDictionary() as? [String: Any] {
                    for (k, v) in dict { req.setValue(String(describing: v), forHTTPHeaderField: k) }
                }
                if let bodyVal = options.objectForKeyedSubscript("body"), !bodyVal.isUndefined, !bodyVal.isNull {
                    req.httpBody = Data(bodyVal.toString().utf8)
                }
            }
            let task = session.dataTask(with: req) { data, response, error in
                queue.async {
                    guard !gate.finished else { return }
                    if let error {
                        _ = onError.call(withArguments: [error.localizedDescription])
                        return
                    }
                    guard let http = response as? HTTPURLResponse else {
                        _ = onError.call(withArguments: ["Non-HTTP response"])
                        return
                    }
                    let bodyData = data ?? Data()
                    guard bodyData.count <= Self.maxFetchBytes else {
                        _ = onError.call(withArguments: ["Response too large"])
                        return
                    }
                    let text = String(data: bodyData, encoding: .utf8) ?? String(decoding: bodyData, as: UTF8.self)
                    var headersDict: [String: String] = [:]
                    for (k, v) in http.allHeaderFields {
                        headersDict[String(describing: k).lowercased()] = String(describing: v)
                    }
                    let payload: [String: Any] = [
                        "ok": (200..<300).contains(http.statusCode),
                        "status": http.statusCode,
                        "statusText": HTTPURLResponse.localizedString(forStatusCode: http.statusCode),
                        "url": http.url?.absoluteString ?? urlString,
                        "headers": headersDict,
                        "body": text,
                    ]
                    _ = onSuccess.call(withArguments: [payload])
                }
            }
            task.resume()
        }
        ctx.setObject(fetchBlock, forKeyedSubscript: "__bbFetch" as NSString)

        // Crypto bridge for crypto-js shim (MD5, SHA1, SHA256, HmacSHA256, AES CBC/ECB)
        let hashBlock: @convention(block) (String, String, String) -> String = { alg, input, key in
            let data = Data(input.utf8)
            switch alg {
            case "MD5":
                return Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
            case "SHA1":
                return Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
            case "SHA256":
                return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            case "HMAC-SHA256":
                let mac = HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: Data(key.utf8)))
                return mac.map { String(format: "%02x", $0) }.joined()
            default:
                return ""
            }
        }
        ctx.setObject(hashBlock, forKeyedSubscript: "__bbHash" as NSString)

        let aesBlock: @convention(block) (String, String, String, String, String) -> String = { op, inputB64, keyHex, ivHex, mode in
            guard let input = Data(base64Encoded: inputB64),
                  let keyData = Self.hexData(keyHex),
                  [16, 24, 32].contains(keyData.count) else { return "" }
            guard let ivData = ivHex.isEmpty ? Data(repeating: 0, count: kCCBlockSizeAES128) : Self.hexData(ivHex),
                  ivData.count == kCCBlockSizeAES128 else { return "" }
            let ccOp = CCOperation(op == "encrypt" ? kCCEncrypt : kCCDecrypt)
            var ccOptions = CCOptions(kCCOptionPKCS7Padding)
            if mode.uppercased() == "ECB" { ccOptions |= CCOptions(kCCOptionECBMode) }
            let outLen = input.count + kCCBlockSizeAES128
            var outBytes = [UInt8](repeating: 0, count: outLen)
            var numBytes = 0
            let status = keyData.withUnsafeBytes { keyPtr in
                ivData.withUnsafeBytes { ivPtr in
                    input.withUnsafeBytes { inPtr in
                        CCCrypt(ccOp, CCAlgorithm(kCCAlgorithmAES), ccOptions,
                                keyPtr.baseAddress, keyData.count,
                                ivPtr.baseAddress,
                                inPtr.baseAddress, input.count,
                                &outBytes, outLen, &numBytes)
                    }
                }
            }
            guard status == kCCSuccess else { return "" }
            return Data(outBytes.prefix(numBytes)).base64EncodedString()
        }
        ctx.setObject(aesBlock, forKeyedSubscript: "__bbAES" as NSString)
    }

    // MARK: Result parsing

    private static func parseResults(_ value: JSValue, scraperID: String, scraperName: String) -> [AddonRelease] {
        guard let array = value.toArray() else { return [] }
        var out: [AddonRelease] = []
        for item in array {
            guard let dict = item as? [String: Any],
                  let urlStr = dict["url"] as? String,
                  let url = URL(string: urlStr.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { continue }
            let name = (dict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? scraperName
            let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? (dict["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? name
            let quality = dict["quality"] as? String
            let sizeText = dict["size"] as? String
            var headers: [String: String] = [:]
            if let rawHeaders = dict["headers"] as? [String: Any] {
                for (k, v) in rawHeaders where headers.count < 16 {
                    let key = k.trimmingCharacters(in: .whitespacesAndNewlines)
                    let val = String(describing: v).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !key.isEmpty, !val.isEmpty, !key.contains("\r"), !key.contains("\n"),
                          !val.contains("\r"), !val.contains("\n") else { continue }
                    headers[key] = val
                }
            }
            var subs: [StreamSubtitle] = []
            if let rawSubs = dict["subtitles"] as? [[String: Any]] {
                for s in rawSubs {
                    guard let sURLStr = s["url"] as? String, let sURL = URL(string: sURLStr) else { continue }
                    let lang = (s["lang"] as? String) ?? (s["language"] as? String) ?? "und"
                    let sid = (s["id"] as? String) ?? sURL.absoluteString
                    subs.append(StreamSubtitle(id: sid, url: sURL, lang: lang))
                }
            }
            let digest = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
            let label = [name, quality].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            let release = AddonRelease(
                id: "link:\(digest)",
                title: title,
                name: label.isEmpty ? scraperName : label,
                infoHash: nil,
                fileIndex: nil,
                trackers: [],
                seeders: nil,
                sizeText: sizeText,
                resolution: quality.flatMap { ReleaseNameParser.parse(label: $0, description: "", filename: nil).resolution },
                container: nil,
                url: url,
                addonID: "nuvio.\(scraperID)",
                addonName: scraperName,
                cache: .unknown,
                requestHeaders: headers,
                subtitles: subs
            )
            out.append(release)
        }
        return out
    }

    private static func jsString(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [s]),
              let arr = String(data: data, encoding: .utf8),
              arr.count >= 2 else { return "\"\"" }
        return String(arr.dropFirst().dropLast())
    }

    private static func hexData(_ hex: String) -> Data? {
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count % 2 == 0 else { return nil }
        var data = Data(capacity: clean.count / 2)
        var i = clean.startIndex
        while i < clean.endIndex {
            let next = clean.index(i, offsetBy: 2)
            guard let byte = UInt8(clean[i..<next], radix: 16) else { return nil }
            data.append(byte)
            i = next
        }
        return data
    }

    private final class OnceGate: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        var finished: Bool { lock.withLock { done } }
        func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }

    private final class TimerBox: @unchecked Sendable {
        private let lock = NSLock()
        private var seq = 0
        private var items: [Int: DispatchWorkItem] = [:]
        func nextID() -> Int { lock.withLock { seq += 1; return seq } }
        func store(_ id: Int, _ item: DispatchWorkItem) { lock.withLock { items[id] = item } }
        func remove(_ id: Int) { lock.withLock { items[id] = nil } }
        func cancel(_ id: Int) { lock.withLock { items.removeValue(forKey: id)?.cancel() } }
    }

    // MARK: JS Runtime Prelude (fetch, URL, URLSearchParams, cheerio, axios, crypto-js)

    private static let runtimePrelude = #"""
    var global = this;
    var globalThis = this;
    var window = this;
    var console = {
      log: function() { __bbLog(Array.prototype.slice.call(arguments).join(' ')); },
      info: function() { __bbLog(Array.prototype.slice.call(arguments).join(' ')); },
      warn: function() { __bbLog(Array.prototype.slice.call(arguments).join(' ')); },
      error: function() { __bbLog(Array.prototype.slice.call(arguments).join(' ')); }
    };

    function fetch(url, options) {
      options = options || {};
      if (options.signal && options.signal.aborted) {
        return Promise.reject(new Error('The operation was aborted.'));
      }
      var opts = Object.assign({}, options);
      opts.headers = Object.assign({}, options.headers || {});
      if (opts.body && opts.body._isFormData) {
        var boundary = '----BlueboxFormBoundary' + Math.random().toString(36).slice(2);
        var parts = opts.body._entries.map(function(e) {
          return '--' + boundary + '\r\nContent-Disposition: form-data; name="' + e[0] + '"\r\n\r\n' + e[1] + '\r\n';
        });
        parts.push('--' + boundary + '--\r\n');
        opts.body = parts.join('');
        if (!opts.headers['Content-Type'] && !opts.headers['content-type']) {
          opts.headers['Content-Type'] = 'multipart/form-data; boundary=' + boundary;
        }
      } else if (opts.body && opts.body._pairs) {
        opts.body = opts.body.toString();
        if (!opts.headers['Content-Type'] && !opts.headers['content-type']) {
          opts.headers['Content-Type'] = 'application/x-www-form-urlencoded;charset=UTF-8';
        }
      }
      return new Promise(function(resolve, reject) {
        var settled = false;
        if (options.signal && typeof options.signal.addEventListener === 'function') {
          options.signal.addEventListener('abort', function() {
            if (!settled) { settled = true; reject(new Error('The operation was aborted.')); }
          });
        }
        __bbFetch(String(url), opts, function(res) {
          if (settled) return;
          settled = true;
          var hdrs = res.headers || {};
          resolve({
            ok: !!res.ok,
            status: res.status || 0,
            statusText: res.statusText || '',
            url: res.url || String(url),
            headers: {
              get: function(k) { return hdrs[String(k).toLowerCase()] || null; },
              has: function(k) { return Object.prototype.hasOwnProperty.call(hdrs, String(k).toLowerCase()); }
            },
            text: function() { return Promise.resolve(res.body || ''); },
            json: function() {
              try { return Promise.resolve(JSON.parse(res.body || 'null')); }
              catch (e) { return Promise.reject(e); }
            }
          });
        }, function(err) {
          if (settled) return;
          settled = true;
          reject(new Error(String(err)));
        });
      });
    }

    function AbortSignal() {
      this.aborted = false;
      this.reason = undefined;
      this._listeners = [];
    }
    AbortSignal.prototype.addEventListener = function(type, fn) {
      if (type === 'abort' && typeof fn === 'function') this._listeners.push(fn);
    };
    AbortSignal.prototype.removeEventListener = function(type, fn) {
      if (type === 'abort') this._listeners = this._listeners.filter(function(f) { return f !== fn; });
    };
    AbortSignal.timeout = function(ms) {
      var ctrl = new AbortController();
      setTimeout(function() { ctrl.abort(new Error('TimeoutError')); }, ms);
      return ctrl.signal;
    };
    function AbortController() {
      this.signal = new AbortSignal();
    }
    AbortController.prototype.abort = function(reason) {
      if (this.signal.aborted) return;
      this.signal.aborted = true;
      this.signal.reason = reason || new Error('AbortError');
      this.signal._listeners.slice().forEach(function(fn) { try { fn(); } catch (_) {} });
    };

    function FormData() {
      this._isFormData = true;
      this._entries = [];
    }
    FormData.prototype.append = function(k, v) { this._entries.push([String(k), String(v)]); };
    FormData.prototype.set = function(k, v) {
      this._entries = this._entries.filter(function(e) { return e[0] !== String(k); });
      this._entries.push([String(k), String(v)]);
    };
    FormData.prototype.get = function(k) {
      for (var i = 0; i < this._entries.length; i++) if (this._entries[i][0] === String(k)) return this._entries[i][1];
      return null;
    };
    FormData.prototype.has = function(k) { return this.get(k) !== null; };
    FormData.prototype.delete = function(k) { this._entries = this._entries.filter(function(e) { return e[0] !== String(k); }); };
    FormData.prototype.entries = function() { return this._entries.slice(); };
    FormData.prototype.forEach = function(fn) { this._entries.forEach(function(e) { fn(e[1], e[0]); }); };

    function TextEncoder() {}
    TextEncoder.prototype.encode = function(str) {
      var s = unescape(encodeURIComponent(String(str || '')));
      var arr = new Uint8Array(s.length);
      for (var i = 0; i < s.length; i++) arr[i] = s.charCodeAt(i);
      return arr;
    };
    function TextDecoder() {}
    TextDecoder.prototype.decode = function(bytes) {
      if (!bytes) return '';
      var arr = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes.buffer || bytes);
      var s = '';
      for (var i = 0; i < arr.length; i++) s += String.fromCharCode(arr[i]);
      try { return decodeURIComponent(escape(s)); } catch (_) { return s; }
    };

    var Buffer = (function() {
      function make(bytes) {
        var u8 = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
        u8.toString = function(enc) {
          var e = String(enc || 'utf8').toLowerCase();
          if (e === 'hex') {
            var h = '';
            for (var i = 0; i < u8.length; i++) h += ('0' + u8[i].toString(16)).slice(-2);
            return h;
          }
          var bin = '';
          for (var j = 0; j < u8.length; j++) bin += String.fromCharCode(u8[j]);
          if (e === 'base64' || e === 'base64url') {
            var b = btoa(bin);
            return e === 'base64url' ? b.replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '') : b;
          }
          if (e === 'latin1' || e === 'binary') return bin;
          return new TextDecoder().decode(u8);
        };
        return u8;
      }
      return {
        isBuffer: function(v) { return v instanceof Uint8Array; },
        alloc: function(size, fill) {
          var a = new Uint8Array(size);
          if (typeof fill === 'number') a.fill(fill);
          return make(a);
        },
        concat: function(list) {
          var total = 0;
          for (var i = 0; i < list.length; i++) total += list[i].length;
          var out = new Uint8Array(total);
          var offset = 0;
          for (var j = 0; j < list.length; j++) { out.set(list[j], offset); offset += list[j].length; }
          return make(out);
        },
        from: function(input, encoding) {
          if (input instanceof Uint8Array || Array.isArray(input)) return make(input);
          var s = String(input || '');
          var e = String(encoding || 'utf8').toLowerCase();
          if (e === 'base64' || e === 'base64url') {
            var bin = atob(s);
            var arr = new Uint8Array(bin.length);
            for (var i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i);
            return make(arr);
          }
          if (e === 'hex') {
            var len = Math.floor(s.length / 2);
            var h = new Uint8Array(len);
            for (var k = 0; k < len; k++) h[k] = parseInt(s.substr(k * 2, 2), 16);
            return make(h);
          }
          if (e === 'latin1' || e === 'binary') {
            var l = new Uint8Array(s.length);
            for (var m = 0; m < s.length; m++) l[m] = s.charCodeAt(m) & 0xff;
            return make(l);
          }
          return make(new TextEncoder().encode(s));
        }
      };
    })();

    function URLSearchParams(init) {
      this._pairs = [];
      if (typeof init === 'string') {
        var s = init.charAt(0) === '?' ? init.slice(1) : init;
        if (s) {
          s.split('&').forEach(function(part) {
            var idx = part.indexOf('=');
            var k = idx >= 0 ? part.slice(0, idx) : part;
            var v = idx >= 0 ? part.slice(idx + 1) : '';
            this._pairs.push([decodeURIComponent(k.replace(/\+/g, ' ')), decodeURIComponent(v.replace(/\+/g, ' '))]);
          }, this);
        }
      } else if (init && typeof init === 'object') {
        Object.keys(init).forEach(function(k) { this._pairs.push([k, String(init[k])]); }, this);
      }
    }
    URLSearchParams.prototype.append = function(k, v) { this._pairs.push([String(k), String(v)]); };
    URLSearchParams.prototype.set = function(k, v) {
      this._pairs = this._pairs.filter(function(p) { return p[0] !== String(k); });
      this._pairs.push([String(k), String(v)]);
    };
    URLSearchParams.prototype.get = function(k) {
      for (var i = 0; i < this._pairs.length; i++) if (this._pairs[i][0] === String(k)) return this._pairs[i][1];
      return null;
    };
    URLSearchParams.prototype.toString = function() {
      return this._pairs.map(function(p) { return encodeURIComponent(p[0]) + '=' + encodeURIComponent(p[1]); }).join('&');
    };

    function URL(input, base) {
      var full = String(input);
      if (base && !/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(full)) {
        var b = String(base).replace(/\/[^\/]*$/, '/');
        full = full.charAt(0) === '/' ? String(base).replace(/^([a-zA-Z]+:\/\/[^\/]+).*$/, '$1') + full : b + full;
      }
      var m = full.match(/^([a-zA-Z][a-zA-Z0-9+.-]*:)\/\/([^\/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/);
      this.href = full;
      this.protocol = m ? m[1] : '';
      this.host = m ? m[2] : '';
      this.hostname = this.host.split(':')[0];
      this.port = this.host.indexOf(':') >= 0 ? this.host.split(':')[1] : '';
      this.pathname = m ? (m[3] || '/') : full;
      this.search = m && m[4] ? m[4] : '';
      this.hash = m && m[5] ? m[5] : '';
      this.origin = this.protocol && this.host ? this.protocol + '//' + this.host : '';
      this.searchParams = new URLSearchParams(this.search);
    }
    URL.prototype.toString = function() { return this.href; };

    // Lightweight cheerio shim for HTML scraping.
    var __bbCheerio = (function() {
      function decodeEntities(s) {
        return String(s || '')
          .replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>')
          .replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&nbsp;/g, ' ');
      }
      function parseHTML(html) {
        var root = { tag: '#root', attrs: {}, children: [], text: '', parent: null };
        var stack = [root];
        var voidTags = { area:1, base:1, br:1, col:1, embed:1, hr:1, img:1, input:1, link:1, meta:1, param:1, source:1, track:1, wbr:1 };
        var re = /<!--[\s\S]*?-->|<\/([a-zA-Z0-9-]+)\s*>|<([a-zA-Z0-9-]+)([^>]*?)(\/?)>|([^<]+)/g;
        var m;
        while ((m = re.exec(html)) !== null) {
          var parent = stack[stack.length - 1];
          if (m[1]) {
            var closeTag = m[1].toLowerCase();
            for (var i = stack.length - 1; i > 0; i--) {
              if (stack[i].tag === closeTag) { stack.length = i; break; }
            }
          } else if (m[2]) {
            var tag = m[2].toLowerCase();
            var attrs = {};
            var attrRe = /([a-zA-Z0-9_:@-]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/g;
            var am;
            while ((am = attrRe.exec(m[3] || '')) !== null) {
              attrs[am[1].toLowerCase()] = decodeEntities(am[2] !== undefined ? am[2] : (am[3] !== undefined ? am[3] : (am[4] !== undefined ? am[4] : '')));
            }
            var node = { tag: tag, attrs: attrs, children: [], text: '', parent: parent };
            parent.children.push(node);
            if (!m[4] && !voidTags[tag]) stack.push(node);
          } else if (m[5]) {
            parent.children.push({ tag: '#text', attrs: {}, children: [], text: decodeEntities(m[5]), parent: parent });
          }
        }
        return root;
      }
      function matchesSimple(node, sel) {
        if (!node || node.tag === '#text' || node.tag === '#root') return false;
        var rest = sel.trim();
        var tagMatch = rest.match(/^([a-zA-Z0-9*-]+)/);
        if (tagMatch) {
          if (tagMatch[1] !== '*' && node.tag !== tagMatch[1].toLowerCase()) return false;
          rest = rest.slice(tagMatch[1].length);
        }
        var idMatch = rest.match(/#([a-zA-Z0-9_-]+)/);
        if (idMatch && node.attrs.id !== idMatch[1]) return false;
        var classes = [];
        rest.replace(/\.([a-zA-Z0-9_-]+)/g, function(_, c) { classes.push(c); });
        if (classes.length) {
          var nodeClasses = String(node.attrs['class'] || '').split(/\s+/);
          for (var i = 0; i < classes.length; i++) if (nodeClasses.indexOf(classes[i]) < 0) return false;
        }
        var attrRe = /\[([a-zA-Z0-9_-]+)(?:([*^$~|]?=)(?:"([^"]*)"|'([^']*)'|([^\]]*)))?\]/g;
        var am;
        while ((am = attrRe.exec(rest)) !== null) {
          var k = am[1].toLowerCase();
          if (!Object.prototype.hasOwnProperty.call(node.attrs, k)) return false;
          if (am[2]) {
            var val = node.attrs[k];
            var want = am[3] !== undefined ? am[3] : (am[4] !== undefined ? am[4] : (am[5] || ''));
            if (am[2] === '=' && val !== want) return false;
            if (am[2] === '*=' && val.indexOf(want) < 0) return false;
            if (am[2] === '^=' && val.indexOf(want) !== 0) return false;
            if (am[2] === '$=' && val.slice(-want.length) !== want) return false;
          }
        }
        return true;
      }
      function queryAll(roots, selector) {
        var results = [];
        selector.split(',').forEach(function(part) {
          var tokens = part.trim().split(/\s+/).filter(Boolean);
          if (!tokens.length) return;
          var current = roots.slice();
          var directChild = false;
          for (var t = 0; t < tokens.length; t++) {
            if (tokens[t] === '>') { directChild = true; continue; }
            var next = [];
            var sel = tokens[t];
            var walk = function(node, depth) {
              if (depth > 0 && matchesSimple(node, sel) && next.indexOf(node) < 0) next.push(node);
              if (directChild && depth >= 1) return;
              for (var i = 0; i < node.children.length; i++) walk(node.children[i], depth + 1);
            };
            for (var r = 0; r < current.length; r++) walk(current[r], 0);
            current = next;
            directChild = false;
          }
          current.forEach(function(n) { if (results.indexOf(n) < 0) results.push(n); });
        });
        return results;
      }
      function textOf(node) {
        if (node.tag === '#text') return node.text;
        return node.children.map(textOf).join('');
      }
      function wrap(nodes) {
        var obj = {
          length: nodes.length,
          each: function(fn) { for (var i = 0; i < nodes.length; i++) if (fn.call(nodes[i], i, nodes[i]) === false) break; return obj; },
          map: function(fn) { var arr = []; for (var i = 0; i < nodes.length; i++) { var v = fn.call(nodes[i], i, nodes[i]); if (v !== null && v !== undefined) arr.push(v); } return { get: function() { return arr; } }; },
          find: function(sel) { return wrap(queryAll(nodes, sel)); },
          attr: function(k) { return nodes[0] ? nodes[0].attrs[String(k).toLowerCase()] : undefined; },
          data: function(k) { return nodes[0] ? nodes[0].attrs['data-' + String(k).toLowerCase()] : undefined; },
          text: function() { return nodes.map(textOf).join(''); },
          html: function() { return nodes[0] ? textOf(nodes[0]) : null; },
          first: function() { return wrap(nodes.length ? [nodes[0]] : []); },
          last: function() { return wrap(nodes.length ? [nodes[nodes.length - 1]] : []); },
          eq: function(i) { var idx = i < 0 ? nodes.length + i : i; return wrap(nodes[idx] ? [nodes[idx]] : []); },
          get: function(i) { return i === undefined ? nodes.slice() : nodes[i]; },
          children: function(sel) {
            var kids = [];
            nodes.forEach(function(n) { n.children.forEach(function(c) { if (c.tag !== '#text' && (!sel || matchesSimple(c, sel))) kids.push(c); }); });
            return wrap(kids);
          },
          parent: function() {
            var ps = [];
            nodes.forEach(function(n) { if (n.parent && n.parent.tag !== '#root' && ps.indexOf(n.parent) < 0) ps.push(n.parent); });
            return wrap(ps);
          }
        };
        for (var i = 0; i < nodes.length; i++) obj[i] = nodes[i];
        return obj;
      }
      return {
        load: function(html) {
          var root = parseHTML(String(html || ''));
          var $ = function(sel) {
            if (typeof sel === 'string') return wrap(queryAll([root], sel));
            if (sel && sel.tag) return wrap([sel]);
            return wrap([]);
          };
          $.html = function() { return String(html || ''); };
          $.text = function() { return textOf(root); };
          return $;
        }
      };
    })();

    // Lightweight axios shim over fetch.
    var __bbAxios = (function() {
      function request(config) {
        var url = config.url || '';
        if (config.baseURL && !/^https?:\/\//i.test(url)) url = config.baseURL.replace(/\/$/, '') + '/' + url.replace(/^\//, '');
        if (config.params) {
          var qs = new URLSearchParams(config.params).toString();
          if (qs) url += (url.indexOf('?') >= 0 ? '&' : '?') + qs;
        }
        var opts = { method: (config.method || 'GET').toUpperCase(), headers: config.headers || {} };
        if (config.data !== undefined) {
          opts.body = typeof config.data === 'string' ? config.data : JSON.stringify(config.data);
          if (!opts.headers['Content-Type'] && !opts.headers['content-type'] && typeof config.data !== 'string') {
            opts.headers['Content-Type'] = 'application/json';
          }
        }
        return fetch(url, opts).then(function(res) {
          return res.text().then(function(text) {
            var data = text;
            try { data = JSON.parse(text); } catch (_) {}
            var out = { data: data, status: res.status, statusText: res.statusText, headers: res.headers, config: config };
            if (!res.ok) { var err = new Error('Request failed with status code ' + res.status); err.response = out; throw err; }
            return out;
          });
        });
      }
      function make(defaults) {
        var fn = function(urlOrCfg, cfg) {
          var merged = Object.assign({}, defaults || {}, typeof urlOrCfg === 'string' ? Object.assign({ url: urlOrCfg }, cfg || {}) : (urlOrCfg || {}));
          return request(merged);
        };
        ['get', 'delete', 'head'].forEach(function(m) {
          fn[m] = function(url, cfg) { return fn(Object.assign({ url: url, method: m }, cfg || {})); };
        });
        ['post', 'put', 'patch'].forEach(function(m) {
          fn[m] = function(url, data, cfg) { return fn(Object.assign({ url: url, method: m, data: data }, cfg || {})); };
        });
        fn.create = function(d) { return make(Object.assign({}, defaults || {}, d || {})); };
        fn.default = fn;
        return fn;
      }
      return make({});
    })();

    // Lightweight crypto-js shim backed by native CryptoKit / CommonCrypto.
    var __bbCryptoJS = (function() {
      function strToHex(s) {
        var out = '';
        for (var i = 0; i < s.length; i++) out += ('0' + (s.charCodeAt(i) & 0xff).toString(16)).slice(-2);
        return out;
      }
      function hexToStr(hex) {
        var out = '';
        for (var i = 0; i < hex.length; i += 2) out += String.fromCharCode(parseInt(hex.substr(i, 2), 16));
        return out;
      }
      function wordObj(rawStr) {
        return {
          _raw: rawStr,
          toString: function(enc) {
            if (!enc || enc === encHex) return strToHex(rawStr);
            if (enc === encBase64) return btoa(rawStr);
            return rawStr;
          }
        };
      }
      var encUtf8 = { parse: function(s) { return wordObj(String(s)); }, stringify: function(w) { return w._raw || String(w); } };
      var encLatin1 = { parse: function(s) { return wordObj(String(s)); }, stringify: function(w) { return w._raw || String(w); } };
      var encHex = { parse: function(s) { return wordObj(hexToStr(String(s))); }, stringify: function(w) { return strToHex(w._raw || String(w)); } };
      var encBase64 = { parse: function(s) { return wordObj(atob(String(s))); }, stringify: function(w) { return btoa(w._raw || String(w)); } };
      function hashWord(hex) { return { toString: function() { return hex; } }; }
      return {
        MD5: function(s) { return hashWord(__bbHash('MD5', String(s), '')); },
        SHA1: function(s) { return hashWord(__bbHash('SHA1', String(s), '')); },
        SHA256: function(s) { return hashWord(__bbHash('SHA256', String(s), '')); },
        HmacSHA256: function(s, k) { return hashWord(__bbHash('HMAC-SHA256', String(s), String(k))); },
        enc: { Utf8: encUtf8, Latin1: encLatin1, Hex: encHex, Base64: encBase64 },
        mode: { CBC: 'CBC', ECB: 'ECB' },
        pad: { Pkcs7: 'Pkcs7' },
        AES: {
          encrypt: function(msg, key, cfg) {
            var kHex = key && key._raw !== undefined ? strToHex(key._raw) : strToHex(String(key));
            var ivHex = cfg && cfg.iv && cfg.iv._raw !== undefined ? strToHex(cfg.iv._raw) : '';
            var mode = cfg && cfg.mode ? String(cfg.mode) : 'CBC';
            var b64 = __bbAES('encrypt', btoa(String(msg)), kHex, ivHex, mode);
            return { toString: function() { return b64; }, ciphertext: encBase64.parse(b64) };
          },
          decrypt: function(cipher, key, cfg) {
            var kHex = key && key._raw !== undefined ? strToHex(key._raw) : strToHex(String(key));
            var ivHex = cfg && cfg.iv && cfg.iv._raw !== undefined ? strToHex(cfg.iv._raw) : '';
            var mode = cfg && cfg.mode ? String(cfg.mode) : 'CBC';
            var b64 = typeof cipher === 'string' ? cipher : (cipher && cipher.toString ? cipher.toString() : '');
            var outB64 = __bbAES('decrypt', b64, kHex, ivHex, mode);
            return wordObj(outB64 ? atob(outB64) : '');
          }
        }
      };
    })();

    function require(name) {
      var n = String(name || '').toLowerCase();
      if (n === 'cheerio' || n === 'cheerio-without-node-native') return __bbCheerio;
      if (n === 'axios') return __bbAxios;
      if (n === 'crypto-js') return __bbCryptoJS;
      if (n === 'node-fetch') return fetch;
      if (n === 'buffer') return { Buffer: Buffer };
      return {};
    }
    """#
}
