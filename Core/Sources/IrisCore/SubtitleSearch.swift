import Foundation
import Compression

/// Only explicit searches use this service. Never accept a NAS URL or a request from the player.
public enum SubtitleSearch {
    public struct Release: Decodable, Identifiable, Sendable {
        public let id: Int
        public let title: String
    }

    public struct Caption: Identifiable, Sendable {
        public let id: Int
        public let episode, language, format, label: String
        fileprivate let url: URL
    }

    private struct Detail: Decodable {
        struct File: Decodable {
            struct Attachment: Decodable {
                struct Info: Decodable {
                    let language_code, language, format, name: String?
                }
                let id: Int
                let type: String
                let url: String?
                let info: Info?
            }
            let filename: String
            let attachments: [Attachment]?
        }
        let files: [File]?
    }

    public static func suggestion(_ title: String) -> String {
        guard !title.contains("/"), !title.contains("\\"), !title.contains("@") else { return "" }
        let file = title as NSString
        let media = ["m2ts", "mts", "mp4", "mkv", "ts", "mov", "avi", "iso", "m4v"]
        let name = (media.contains(file.pathExtension.lowercased()) ? file.deletingPathExtension : title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.contains(where: \.isLetter) ? name : ""
    }

    /// Never guess between different editions or episode numbers.
    public static func exactRelease(_ list: [Release], for title: String) -> Release? {
        func normalized(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .split(whereSeparator: { $0.isWhitespace || $0 == "_" || $0 == "." }).joined(separator: " ")
        }
        let key = normalized(title)
        guard !key.isEmpty else { return nil }
        let matches = list.filter { normalized(suggestion($0.title)) == key }
        return matches.count == 1 ? matches.first : nil
    }

    public static func search(_ query: String) async throws -> [Release] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        let data = try await feed([URLQueryItem(name: "q", value: term)])
        return try JSONDecoder().decode([Release].self, from: data)
    }

    public static func captions(_ release: Release) async throws -> [Caption] {
        try parse(await feed([.init(name: "show", value: "torrent"), .init(name: "id", value: String(release.id))]))
    }

    static func parse(_ data: Data) throws -> [Caption] {
        let detail = try JSONDecoder().decode(Detail.self, from: data)
        var result = [Caption]()
        let locale = Locale(identifier: "zh-Hans")
        for file in detail.files ?? [] {
            for track in file.attachments ?? [] where track.type == "subtitle" {
                guard let info = track.info, let format = info.format?.uppercased(),
                      ["ASS", "SSA", "SRT"].contains(format),
                      let raw = track.url, let url = URL(string: raw), allowed(url),
                      url.host == "storage.animetosho.net", url.path.hasPrefix("/attachments/"),
                      url.pathExtension == "xz" else { continue }
                let lang = info.language_code.flatMap { locale.localizedString(forLanguageCode: $0) }
                result.append(Caption(id: track.id, episode: file.filename, language: lang ?? info.language ?? "未标记语言",
                                      format: format, label: info.name ?? "", url: url))
            }
        }
        return result
    }

    static func download(_ caption: Caption) async throws -> SavedSubtitle {
        let data = try unpack(await get(caption.url))
        let label = [caption.language, caption.label].filter { !$0.isEmpty }.joined(separator: " · ")
        let clean = label.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)).joined(separator: " ")
        let name = "\(clean.prefix(80)).\(caption.format.lowercased())"
        return SavedSubtitle(name: name, source: "Anime Tosho", data: data)
    }

    static func unpack(_ data: Data) throws -> Data {
        guard data.starts(with: [0xfd, 0x37, 0x7a, 0x58, 0x5a, 0]) else { throw URLError(.cannotDecodeContentData) }
        let capacity = Int(DiscSubtitles.supportedSize.upperBound) + 1
        var output = Data(count: capacity)
        let count = output.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_LZMA)
            }
        }
        guard count > 0, count < capacity else { throw URLError(.cannotDecodeContentData) }
        output.count = count
        return output
    }

    private static func feed(_ query: [URLQueryItem]) async throws -> Data {
        var parts = URLComponents(string: "https://feed.animetosho.net/json")!
        parts.queryItems = query
        guard let url = parts.url else { throw URLError(.badURL) }
        return try await get(url)
    }

    static func allowed(_ url: URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil && url.port == nil &&
        ["feed.animetosho.net", "storage.animetosho.net"].contains(url.host ?? "")
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url.map(SubtitleSearch.allowed) == true ? request : nil)
        }
    }

    private static func get(_ url: URL) async throws -> Data {
        guard allowed(url) else { throw URLError(.badURL) }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: Redirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        let cap = Int(DiscSubtitles.supportedSize.upperBound)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= cap else {
            throw URLError(.badServerResponse)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < cap else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
}
