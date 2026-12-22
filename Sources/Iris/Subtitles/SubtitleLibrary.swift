import Foundation
import CryptoKit

struct SubtitleAsset: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let format: SubtitleDocument.Format
    let eventCount: Int
    let requiredFonts: [String]
    let aspectRatio: Double
    let embeddedFonts: Bool?
    let fontDisplayNames: [String: String]?
    let importedAt: Date
}

/// A confirmed relationship, scoped to both the disc edition and actual title.
struct SubtitleContext: Codable, Hashable, Sendable {
    let discFingerprint: String
    let titleIndex: Int
    let durationMilliseconds: Int64
}

struct SubtitleBinding: Codable, Sendable {
    let context: SubtitleContext
    let assetID: String
    let delayMilliseconds: Int64
}

struct SubtitleFontAsset: Codable, Sendable {
    let id: String
    let fileExtension: String
    let names: [String]
}

struct SubtitleLibrarySnapshot: Sendable {
    let assets: [SubtitleAsset]
    let bindings: [SubtitleBinding]
    let fonts: [SubtitleFontAsset]
}

enum SubtitleStorage {
    static let root: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return adoptLegacyLibrary(
            from: support.appending(path: "BDMenuPlayer/SubtitleLibrary", directoryHint: .isDirectory),
            to: support.appending(path: "Iris/SubtitleLibrary", directoryHint: .isDirectory)
        )
    }()
    /// The app was called BD Menu Player through 0.4.0. Copies that library once
    /// and leaves the original, so going back to the old app loses nothing.
    static func adoptLegacyLibrary(from legacy: URL, to current: URL) -> URL {
        let files = FileManager.default
        if !files.fileExists(atPath: current.path), files.fileExists(atPath: legacy.path) {
            try? files.createDirectory(at: current.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? files.copyItem(at: legacy, to: current)
        }
        return current
    }
    static var fonts: URL { root.appending(path: "Fonts", directoryHint: .isDirectory) }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

/// Single writer, versioned atomic metadata, content-addressed originals.
/// No playback work or renderer internals belong in persistent storage.
actor SubtitleLibrary {
    enum Failure: LocalizedError {
        case newerVersion, corrupt, missingAsset
        var errorDescription: String? {
            switch self {
            case .newerVersion: "字幕库由较新的软件版本创建，暂时无法修改。"
            case .corrupt: "字幕库记录无法读取。原字幕仍保留，请检查字幕库文件。"
            case .missingAsset: "字幕库里的文件缺失，请重新导入。"
            }
        }
    }
    private struct Index: Codable {
        var version = 1
        var assets: [SubtitleAsset] = []
        var bindings: [SubtitleBinding] = []
        var fonts: [SubtitleFontAsset] = []
    }
    let root: URL
    private var index: Index?
    init(root: URL = SubtitleStorage.root) { self.root = root }
    private var metadata: URL { root.appending(path: "library.json") }

    func snapshot() throws -> SubtitleLibrarySnapshot {
        let value = try load()
        return .init(assets: value.assets.sorted { $0.importedAt > $1.importedAt }, bindings: value.bindings, fonts: value.fonts)
    }
    func url(for asset: SubtitleAsset) -> URL {
        root.appending(path: "Originals/\(asset.id).\(asset.format.rawValue)")
    }

    func importSubtitle(data: Data, name: String, extension ext: String) throws -> SubtitleAsset {
        let document = try SubtitleDocument(data: data, extension: ext)
        let id = SubtitleStorage.hash(Data(document.format.rawValue.utf8) + data)
        var value = try load()
        if let existing = value.assets.first(where: { $0.id == id }) {
            // Restore a missing managed file from the newly supplied original.
            try writeOriginal(data, asset: existing)
            return existing
        }
        let asset = SubtitleAsset(id: id, name: name, format: document.format, eventCount: document.eventCount,
            requiredFonts: document.requiredFonts, aspectRatio: document.displayAspectRatio, embeddedFonts: document.hasEmbeddedFonts, fontDisplayNames: document.fontDisplayNames, importedAt: Date())
        try writeOriginal(data, asset: asset)
        value.assets.append(asset)
        try save(value)
        return asset
    }

    func assetWithFontLabels(_ asset: SubtitleAsset) throws -> SubtitleAsset {
        guard asset.fontDisplayNames == nil else { return asset }
        let document = try SubtitleDocument(url: url(for: asset))
        let updated = SubtitleAsset(id: asset.id, name: asset.name, format: asset.format,
            eventCount: asset.eventCount, requiredFonts: asset.requiredFonts, aspectRatio: asset.aspectRatio,
            embeddedFonts: document.hasEmbeddedFonts, fontDisplayNames: document.fontDisplayNames, importedAt: asset.importedAt)
        var value = try load()
        if let index = value.assets.firstIndex(where: { $0.id == asset.id }) { value.assets[index] = updated; try save(value) }
        return updated
    }

    func remember(assetID: String, context: SubtitleContext, delay: Int64) throws {
        var value = try load()
        guard value.assets.contains(where: { $0.id == assetID }) else { throw Failure.missingAsset }
        value.bindings.removeAll { $0.context == context }
        value.bindings.append(.init(context: context, assetID: assetID, delayMilliseconds: delay))
        try save(value)
    }

    func forget(context: SubtitleContext) throws {
        var value = try load()
        value.bindings.removeAll { $0.context == context }
        try save(value)
    }

    func importFont(data: Data, extension ext: String, names: [String]) throws -> URL {
        guard ["ttf", "otf", "ttc"].contains(ext.lowercased()), !names.isEmpty else { throw SubtitleDocument.Failure.unreadable }
        var value = try load()
        let id = SubtitleStorage.hash(data)
        let existing = value.fonts.first { $0.id == id }
        let font = existing ?? SubtitleFontAsset(id: id, fileExtension: ext.lowercased(), names: names)
        let directory = root.appending(path: "Fonts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "\(id).\(font.fileExtension)")
        if !FileManager.default.fileExists(atPath: url.path) { try data.write(to: url, options: .atomic) }
        if existing == nil { value.fonts.append(font); try save(value) }
        return url
    }

    /// Renderer input is derived and disposable; originals never live in Caches.
    /// Identity includes original bytes and font inventory. Reloading with new
    /// fonts gets a distinct URI so an old decoder is not reused accidentally.
    func preparedURL(for asset: SubtitleAsset) throws -> URL {
        let value = try load()
        let fontKey = value.fonts.map(\.id).sorted().joined(separator: ":")
        let key = SubtitleStorage.hash(Data(("renderer-v1:" + asset.id + ":" + fontKey).utf8))
        let folder = root.appending(path: "Prepared", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = folder.appending(path: "\(key).ass")
        if !FileManager.default.fileExists(atPath: output.path) {
            let original = try Data(contentsOf: url(for: asset))
            guard SubtitleStorage.hash(Data(asset.format.rawValue.utf8) + original) == asset.id else { throw Failure.corrupt }
            let document = try SubtitleDocument(data: original, extension: asset.format.rawValue)
            try document.rendererData().write(to: output, options: .atomic)
        }
        // Bounded by count; never prune an original, exported file or font.
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        if files.count > 100 {
            let oldest = files.filter { $0 != output }.sorted {
                ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) <
                ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
            }
            for file in oldest.prefix(files.count - 100) { try? FileManager.default.removeItem(at: file) }
        }
        return output
    }

    private func writeOriginal(_ data: Data, asset: SubtitleAsset) throws {
        let directory = root.appending(path: "Originals", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = url(for: asset)
        if !FileManager.default.fileExists(atPath: target.path) { try data.write(to: target, options: .atomic) }
    }
    private func load() throws -> Index {
        if let index { return index }
        guard FileManager.default.fileExists(atPath: metadata.path) else { let empty = Index(); index = empty; return empty }
        let data = try Data(contentsOf: metadata)
        guard let version = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let number = version["version"] as? Int else { throw Failure.corrupt }
        guard number == 1 else { throw Failure.newerVersion }
        guard let decoded = try? JSONDecoder().decode(Index.self, from: data) else { throw Failure.corrupt }
        index = decoded
        return decoded
    }
    private func save(_ value: Index) throws {
        let data = try JSONEncoder().encode(value)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: metadata, options: .atomic)
        index = value
    }
}
