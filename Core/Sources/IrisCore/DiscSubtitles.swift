import CryptoKit
import Foundation

/// The same disc identifier used by Seikou / TheDiscDB. Only directory metadata
/// participates. This is a catalogue key, not a security or integrity check.
struct DiscIdentity: Sendable {
    let subtitles: String
    let titleFile: String?

    init?(_ entries: [SourceEntry]) {
        let streams = entries.filter { !$0.isDirectory && $0.name.lowercased().hasSuffix(".m2ts") }
            .sorted { $0.name.uppercased() < $1.name.uppercased() }
        guard !streams.isEmpty, streams.allSatisfy({ $0.size > 0 }),
              Set(streams.map { $0.name.uppercased() }).count == streams.count else { return nil }
        var md5 = Insecure.MD5()
        for stream in streams {
            withUnsafeBytes(of: stream.size.littleEndian) { md5.update(bufferPointer: $0) }
        }
        subtitles = "f." + md5.finalize().map { String(format: "%02X", $0) }.joined()

        // The disc agent indexes titles separately by its sorted (name, size)
        // list. Restrict the serialization to standard Blu-ray stream names.
        guard streams.allSatisfy({ $0.name.range(of: #"^[0-9]{5}\.m2ts$"#, options: .regularExpression) != nil })
        else { titleFile = nil; return }
        let rows = streams.map { "('\($0.name)', \($0.size))" }.joined(separator: ", ")
        let digest = Insecure.SHA1.hash(data: Data("[\(rows)]".utf8))
        titleFile = digest.prefix(8).map { String(format: "%02x", $0) }.joined() + ".title"
    }
}

public struct DiscCaption: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let language: String
    init?(_ entry: SourceEntry, playlist: Int, chapters: Int) {
        let parts = entry.name.components(separatedBy: ".")
        guard parts.count == 7, !parts[4].isEmpty, !parts[5].isEmpty,
              let match = DiscSubtitles.Match(entry, playlist: playlist, chapters: chapters, alternate: true) else { return nil }
        id = entry.name
        name = parts[5]
        language = match.language
    }
}

enum DiscSubtitles {
    /// Filtered NAS view: playlist.language.zero-based-chapter.offsetMs.extension
    static let supportedSize: ClosedRange<Int64> = 1...5 * 1024 * 1024 // Seikou SubtitleStore limit
    static func decode(_ data: Data) -> String? {
        let encoding: String.Encoding
        if data.starts(with: [0xff, 0xfe, 0, 0]) || data.starts(with: [0, 0, 0xfe, 0xff]) {
            guard data.count.isMultiple(of: 4) else { return nil }
            encoding = .utf32
        } else if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            guard data.count.isMultiple(of: 2) else { return nil }
            encoding = .utf16
        } else if String(data: data, encoding: .utf8) != nil {
            encoding = .utf8
        } else {
            encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        }
        guard var text = String(data: data, encoding: encoding),
              !text.contains("\u{FFFD}"), !text.unicodeScalars.contains(where: { $0.value < 32 && ![9, 10, 13].contains($0.value) }) else { return nil }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        return text
    }

    struct Match {
        init?(manual entry: SourceEntry) {
            let ext = (entry.name as NSString).pathExtension.lowercased()
            guard !entry.isDirectory, DiscSubtitles.supportedSize.contains(entry.size),
                  ["ass", "ssa", "srt"].contains(ext) else { return nil }
            self.entry = entry
            chapter = 0
            offset = 0
            language = "und"
            format = ext
        }

        let entry: SourceEntry
        let chapter: Int
        let offset: Int
        let language: String
        let format: String
        init?(_ entry: SourceEntry, playlist: Int, chapters: Int, alternate: Bool = false) {
            let parts = entry.name.components(separatedBy: ".")
            guard !entry.isDirectory, DiscSubtitles.supportedSize.contains(entry.size),
                  parts.count == (alternate ? 7 : 5), parts[0] == String(format: "%05d", playlist),
                  ["zh-Hans", "zh-Hant"].contains(parts[1]),
                  let chapter = Int(parts[2]), (0..<chapters).contains(chapter),
                  let offset = Int32(parts[3]), ["ass", "ssa", "srt"].contains(parts.last!) else { return nil }
            self.entry = entry
            self.chapter = chapter
            self.offset = Int(offset)
            self.language = parts[1]
            self.format = parts.last!
        }
    }

    static func choices(_ entries: [SourceEntry], playlist: Int, chapters: Int) -> [Match] {
        let matches = entries.compactMap { Match($0, playlist: playlist, chapters: chapters) }
        // A language with conflicting attachments needs a human decision.
        return ["zh-Hans", "zh-Hant"].compactMap { language in
            let candidates = matches.filter { $0.language == language }
            return candidates.count == 1 ? candidates.first : nil
        }
    }
}

/// A private folder per attachment keeps different subsets of the same
/// font family apart. No NAS URL or credentials go to the decoder.
final class MatchedSubtitle: Sendable {
    let url: URL
    var fonts: URL { url.deletingLastPathComponent().appendingPathComponent("fonts") }
    let start: Double
    let language: String

    init?(match: DiscSubtitles.Match, data: Data, chapterStart: Double) {
        guard data.count == match.entry.size, let text = DiscSubtitles.decode(data),
              match.format == "srt" ? text.contains(" --> ") : text.contains("[Events]") && text.contains("Dialogue:") else { return nil }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        url = directory.appendingPathComponent("track").appendingPathExtension(match.format)
        start = chapterStart + Double(match.offset) / 1000
        language = match.language
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try Data(text.utf8).write(to: url, options: .atomic)
            // Keep local fonts and per-track attachments in libass's single font directory.
            // Only references are temporary. The bundled files are shared by all tracks.
            if let assets = Bundle.main.url(forResource: "SubtitleFonts", withExtension: nil),
               let files = try? FileManager.default.contentsOfDirectory(at: assets, includingPropertiesForKeys: nil) {
                try? FileManager.default.createDirectory(at: fonts, withIntermediateDirectories: true)
                for file in files where ["otf", "ttf"].contains(file.pathExtension) {
                    try? FileManager.default.createSymbolicLink(at: fonts.appendingPathComponent(file.lastPathComponent), withDestinationURL: file)
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            return nil
        }
    }

    func fetchFonts(for track: String, entries: [SourceEntry], client: WebDAVClient, folder: String) async {
        var remaining: Int64 = 50 * 1024 * 1024 // Seikou FONTS_LIMIT_BYTES per attachment
        for weight in ["Regular", "Bold"] {
            let name = "NotoSansCJKsc-\(weight).otf"
            let remote = track + "." + name
            guard !Task.isCancelled,
                  let entry = entries.first(where: { !$0.isDirectory && $0.name == remote }),
                  entry.size > 0, entry.size <= remaining else { continue }
            remaining -= entry.size
            let url = client.url(folder + "/" + remote)
            guard let (font, size) = try? await client.range(url, 0, Int(entry.size)),
                  size == entry.size, font.count == size, font.starts(with: "OTTO".utf8) else { continue }
            try? FileManager.default.createDirectory(at: fonts, withIntermediateDirectories: true)
            try? font.write(to: fonts.appendingPathComponent(name), options: .atomic)
        }
    }
    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

/// One private copy per movie or playlist. Names never become local paths.
struct SavedSubtitle: Codable, Sendable {
    let name: String
    let source: String
    let data: Data

    func prepare() throws -> MatchedSubtitle {
        let entry = SourceEntry(name: name, isDirectory: false, size: Int64(data.count))
        guard let match = DiscSubtitles.Match(manual: entry),
              let file = MatchedSubtitle(match: match, data: data, chapterStart: 0) else { throw WebDAVError.notFound }
        return file
    }

    static func location(_ id: String, root: URL = .applicationSupportDirectory) -> URL {
        root.appendingPathComponent("Subtitles", isDirectory: true).appendingPathComponent(id + ".plist")
    }
    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(self).write(to: url, options: .atomic)
    }
    static func read(_ url: URL) throws -> SavedSubtitle {
        try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}
