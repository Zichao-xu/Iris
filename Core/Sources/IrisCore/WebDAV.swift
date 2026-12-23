import Foundation

public struct WebDAVServer: Codable, Hashable, Sendable {
    public var url: URL
    public var user: String
    public init(url: URL, user: String) {
        self.url = url
        self.user = user
    }
}

public enum WebDAVError: LocalizedError, Equatable {
    case unauthorized, notFound, status(Int), notWebDAV
    public var errorDescription: String? {
        switch self {
        case .unauthorized: "用户名或密码不对"
        case .notFound: "找不到这个文件夹"
        case .status(let code): "服务器返回了错误（\(code)）"
        case .notWebDAV: "这个地址不是 WebDAV 服务"
        }
    }
}

/// One signed-in connection. Basic and Digest are both answered by URLSession.
public final class WebDAVClient: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public let server: WebDAVServer
    private let password: String
    private var session: URLSession!

    public init(server: WebDAVServer, password: String, timeout: TimeInterval = 20) {
        self.server = server
        self.password = password
        super.init()
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = timeout
        settings.timeoutIntervalForResource = timeout
        settings.httpMaximumConnectionsPerHost = 6
        settings.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: settings, delegate: self, delegateQueue: nil)
    }

    public func invalidate() { session.invalidateAndCancel() }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let method = challenge.protectionSpace.authenticationMethod
        guard method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest else { return (.performDefaultHandling, nil) }
        // A second challenge means the server refused these.
        guard challenge.previousFailureCount == 0, !server.user.isEmpty else { return (.performDefaultHandling, nil) }
        return (.useCredential, URLCredential(user: server.user, password: password, persistence: .forSession))
    }

    func url(_ path: String, directory: Bool = false) -> URL {
        let target = path.split(separator: "/").reduce(server.url) { $0.appending(path: String($1), directoryHint: .notDirectory) }
        // An empty path component adds a slash even with .notDirectory.
        return directory ? target.appending(path: "", directoryHint: .isDirectory) : target
    }

    public func list(_ path: String) async throws -> [SourceEntry] {
        var request = URLRequest(url: url(path, directory: true))
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"<?xml version="1.0"?><propfind xmlns="DAV:"><prop><resourcetype/><getcontentlength/></prop></propfind>"#.utf8)
        let (data, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 207: break
        case 401, 403: throw WebDAVError.unauthorized
        case 404: throw WebDAVError.notFound
        case 200, 405, 501: throw WebDAVError.notWebDAV
        case let code: throw WebDAVError.status(code)
        }
        let parser = MultiStatus(data)
        // The listing starts with the folder itself.
        let own = request.url!.path(percentEncoded: false).split(separator: "/")
        return parser.entries.compactMap { href, isDirectory, size in
            guard let parts = URL(string: href, relativeTo: request.url)?.path(percentEncoded: false).split(separator: "/"),
                  parts.count > own.count, let name = parts.last else { return nil }
            return SourceEntry(name: String(name), isDirectory: isDirectory, size: size)
        }
    }

    /// Bytes from `offset`, and the file's whole size.
    func range(_ url: URL, _ offset: Int64, _ count: Int) async throws -> (Data, Int64) {
        var request = URLRequest(url: url)
        request.setValue("bytes=\(offset)-\(offset + Int64(count) - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw WebDAVError.notWebDAV }
        switch response.statusCode {
        case 206:
            guard let range = response.value(forHTTPHeaderField: "Content-Range"),
                  let total = range.split(separator: "/").last.flatMap({ Int64($0) }),
                  total > offset else { throw WebDAVError.notWebDAV }
            let expected = min(Int64(count), total - offset)
            guard range.lowercased() == "bytes \(offset)-\(offset + expected - 1)/\(total)",
                  data.count == expected else { throw URLError(.badServerResponse) }
            return (data, total)
        case 200 where offset == 0: return (data, Int64(data.count))   // an empty or tiny file
        case 416: return (Data(), 0)
        case 401, 403: throw WebDAVError.unauthorized
        case 404: throw WebDAVError.notFound
        default: throw WebDAVError.status(response.statusCode)
        }
    }
}

private final class MultiStatus: NSObject, XMLParserDelegate {
    private(set) var entries: [(String, Bool, Int64)] = []
    private var text = "", href = "", isDirectory = false, size: Int64 = 0
    init(_ data: Data) {
        super.init()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = self
        parser.parse()
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        text = ""
        if name == "response" { href = ""; isDirectory = false; size = 0 }
        if name == "collection" { isDirectory = true }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "href", href.isEmpty { href = text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if name == "getcontentlength" { size = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
        if name == "response", !href.isEmpty { entries.append((href, isDirectory, size)) }
    }
}

/// A disc folder on a WebDAV share, read ahead far enough for a 48 Mbit/s disc.
public final class WebDAVDiscSource: DiscSource, @unchecked Sendable {
    private let client: WebDAVClient
    private let path: String
    private let lock = NSLock()
    private var files: [ObjectIdentifier: RemoteFile] = [:]
    private var cancelled = false
    private var waiting = 0
    private var failed = false
    private var identification: Task<DiscIdentity?, Never>?
    private static let catalog = ".iris-subtitles"
    private static let refreshInterval = Duration.seconds(20) // Seikou's update cadence

    public var readState: SourceReadState {
        lock.withLock { failed ? .failed : waiting > 0 ? .waiting : .ready }
    }
    fileprivate func beginWait() { lock.withLock { waiting += 1 } }
    fileprivate func endWait(failed: Bool) {
        lock.withLock {
            waiting -= 1
            if failed && !cancelled { self.failed = true }
        }
    }

    public init(client: WebDAVClient, path: String) {
        self.client = client
        self.path = path
    }

    // Each open disc owns a single directory read, shared by title and subtitles.
    private func identity() async -> DiscIdentity? {
        let task = lock.withLock {
            if let identification { return identification }
            let task = Task<DiscIdentity?, Never> { [client, path] in
                guard (try? await client.list(Self.catalog)) != nil, !Task.isCancelled,
                      let clips = try? await client.list(path + "/BDMV/STREAM") else { return nil }
                return DiscIdentity(clips)
            }
            identification = task
            return task
        }
        let result = await task.value
        if result == nil { lock.withLock { if identification == task { identification = nil } } }
        return result
    }

    /// A projected optical drive has one visible mount. Do not scan general libraries.
    public static func mountedDisc(in root: [SourceEntry], client: WebDAVClient) async -> String? {
        guard root.contains(where: { $0.name == catalog && $0.isDirectory }) else { return nil }
        let visible = root.filter { !$0.name.hasPrefix(".") && ($0.isDirectory || $0.isVideo) }
        guard visible.count == 1, let mount = visible.first, mount.isDirectory,
              let contents = try? await client.list(mount.name),
              contents.contains(where: { $0.isDirectory && $0.name.uppercased() == "BDMV" }) else { return nil }
        return "/" + mount.name
    }

    public func discTitle() async -> String? {
        guard let name = await identity()?.titleFile else { return nil }
        while !Task.isCancelled {
            guard let entries = try? await client.list(Self.catalog) else { return nil }
            if let entry = entries.first(where: { $0.name == name && !$0.isDirectory && $0.size > 0 }) {
                let url = client.url(Self.catalog + "/" + name)
                guard let (bytes, size) = try? await client.range(url, 0, Int(entry.size)),
                      size == entry.size, bytes.count == size,
                      let title = String(data: bytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !title.isEmpty, title.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
                return title
            }
            do { try await Task.sleep(for: Self.refreshInterval) } catch { return nil }
        }
        return nil
    }

    /// Optional lookups run outside the media path and never start video prefetch.
    func subtitle(playlist: Int, chapters: [Double]) async -> MatchedSubtitle? {
        guard let disc = await identity() else { return nil }
        let folder = Self.catalog + "/" + disc.subtitles
        while !Task.isCancelled {
            if let entries = try? await client.list(folder) {
                let matches = DiscSubtitles.choices(entries, playlist: playlist, chapters: chapters.count)
                for match in matches {
                    let url = client.url(folder + "/" + match.entry.name)
                    if let (data, size) = try? await client.range(url, 0, Int(match.entry.size)),
                       size == match.entry.size, !Task.isCancelled,
                       let file = MatchedSubtitle(match: match, data: data, chapterStart: chapters[match.chapter]) {
                        await file.fetchFonts(for: match.entry.name, entries: entries, client: client, folder: folder)
                        return Task.isCancelled ? nil : file
                    }
                }
            }
            // Seikou's disc agent may finish matching after playback started.
            // Only poll the cached projection, never the disc.
            do { try await Task.sleep(for: Self.refreshInterval) } catch { return nil }
        }
        return nil
    }

    public func list(_ path: String) -> [SourceEntry]? {
        blocking { [client, base = self.path] in try await client.list(base + "/" + path) }
    }
    public func open(_ path: String) -> DiscFile? {
        let url = client.url(self.path + "/" + path)
        guard let (first, size) = blocking({ [client] in try await client.range(url, 0, RemoteFile.chunk) }), size > 0 else { return nil }
        let file = RemoteFile(client: client, url: url, size: size, first: first, owner: self)
        file.onClose = { [weak self] id in _ = self?.lock.withLock { self?.files.removeValue(forKey: id) } }
        guard lock.withLock({
            guard !cancelled else { return false }
            files[ObjectIdentifier(file)] = file
            return true
        }) else { file.close(); return nil }
        return file
    }
    public func cancel() {
        let open = lock.withLock {
            cancelled = true
            identification?.cancel()
            return Array(files.values)
        }
        open.forEach { $0.close() }
    }

    private func blocking<T>(_ work: @escaping @Sendable () async throws -> T) -> T? {
        if lock.withLock({ cancelled || failed }) { return nil }
        beginWait()
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Result<T, Error>!
        let task = Task.detached {
            do { result = .success(try await work()) } catch { result = .failure(error) }
            done.signal()
        }
        while done.wait(timeout: .now() + 0.1) == .timedOut {
            if lock.withLock({ cancelled }) { task.cancel() }
        }
        // Missing optional files are normal on Blu-ray. A timeout is a source error.
        switch result {
        case .failure(let error as URLError): endWait(failed: error.code != .cancelled)
        case .failure(WebDAVError.status(500...599)): endWait(failed: true)
        default: endWait(failed: false)
        }
        return try? result.get()
    }
}

final class RemoteFile: DiscFile, @unchecked Sendable {
    static let chunk = 1 << 20
    private static let ahead = 32, behind = 4, parallel = 4, attempts = 3

    let size: Int64
    var onClose: ((ObjectIdentifier) -> Void)?
    private let client: WebDAVClient
    private let url: URL
    private let condition = NSCondition()
    private var chunks: [Int: Data]
    private var loading: [Int: Task<Void, Never>] = [:]
    private var failures: [Int: Error] = [:]
    private var position = -1, closed = false
    private weak var owner: WebDAVDiscSource?

    init(client: WebDAVClient, url: URL, size: Int64, first: Data, owner: WebDAVDiscSource) {
        self.owner = owner
        self.client = client
        self.url = url
        self.size = size
        chunks = [0: first]
    }

    func read(at offset: Int64, into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        guard offset < size else { return 0 }
        let index = Int(offset / Int64(Self.chunk)), start = Int(offset % Int64(Self.chunk))
        condition.lock()
        defer { condition.unlock() }
        guard !closed else { throw CancellationError() }
        if position != index {
            position = index
            fill()
        }
        let waiting = chunks[index] == nil
        if waiting { owner?.beginWait() }
        defer { if waiting { owner?.endWait(failed: !closed && failures[index] != nil) } }
        while chunks[index] == nil {
            if closed { throw CancellationError() }
            if let failure = failures[index] { throw failure }
            condition.wait()
        }
        let data = chunks[index]!
        let count = min(buffer.count, data.count - start)
        guard count > 0 else { return 0 }
        data.copyBytes(to: buffer, from: data.startIndex + start ..< data.startIndex + start + count)
        return count
    }

    /// Under the lock: drops what lies outside the window, then asks for the nearest missing parts.
    private func fill() {
        guard !closed else { return }
        let last = Int((size - 1) / Int64(Self.chunk))
        let window = max(0, position - Self.behind)...min(last, position + Self.ahead)
        chunks = chunks.filter { window.contains($0.key) }
        failures = failures.filter { window.contains($0.key) }
        for (index, task) in loading where index < position || !window.contains(index) { task.cancel(); loading[index] = nil }
        // On a cold seek, fetch the requested block before starting speculative reads.
        let end = chunks[position] == nil ? position : window.upperBound
        for index in position...end where chunks[index] == nil && loading[index] == nil {
            if failures[index] != nil { break }
            if loading.count >= Self.parallel { break }
            loading[index] = Task.detached { [weak self] in await self?.load(index) }
        }
    }

    private func load(_ index: Int) async {
        let offset = Int64(index) * Int64(Self.chunk)
        for attempt in 1...Self.attempts {
            if Task.isCancelled { return }
            do {
                let (data, total) = try await client.range(url, offset, Self.chunk)
                guard total == size else { throw URLError(.badServerResponse) }
                finish(index, .success(data))
                return
            } catch {
                // Never stack three full optical-drive timeouts for one missing block.
                if attempt == Self.attempts || (error as? URLError)?.code == .timedOut {
                    finish(index, .failure(error))
                    return
                }
            }
        }
    }

    private func finish(_ index: Int, _ result: Result<Data, Error>) {
        condition.lock()
        defer { condition.unlock() }
        if Task.isCancelled || closed { return }
        loading[index] = nil
        switch result {
        case .success(let data): chunks[index] = data
        case .failure(let error): failures[index] = error
        }
        fill()
        condition.broadcast()
    }

    func close() {
        condition.lock()
        let first = !closed
        closed = true
        loading.values.forEach { $0.cancel() }
        loading = [:]
        chunks = [:]
        condition.broadcast()
        condition.unlock()
        if first { onClose?(ObjectIdentifier(self)) }
    }
}
