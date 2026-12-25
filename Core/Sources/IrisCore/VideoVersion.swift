import Foundation

/// Only explicitly named sibling encodes, never numbered Blu-ray stream files.
public struct VideoVersion: Identifiable, Equatable, Sendable {
    public let id: String
    public let height: Int
    let title: String

    public init?(_ name: String) {
        guard SourceEntry(name: name, isDirectory: false).isVideo,
              !name.contains("/"), !name.contains("\\"), !name.hasPrefix(".") else { return nil }
        let stem = (name as NSString).deletingPathExtension
        let parts = stem.split(whereSeparator: { " ._-[]()".contains($0) })
        guard let last = parts.last, parts.count >= 2 else { return nil }
        let suffix = last.lowercased()
        let resolution = suffix == "4k" ? 2160 : suffix.hasSuffix("p") ? Int(suffix.dropLast()) : nil
        guard let resolution, resolution > 0 else { return nil }
        let title = String(stem[..<last.startIndex]).trimmingCharacters(in: CharacterSet(charactersIn: " ._-[("))
        guard !title.isEmpty else { return nil }
        self.title = title
        id = name
        height = resolution
    }

    public func alternatives(in entries: [SourceEntry]) -> [VideoVersion] {
        entries.compactMap { item in
            guard !item.isDirectory, item.size > 0, let other = VideoVersion(item.name),
                  other.title == title, other.height != height else { return nil }
            return other
        }.sorted { $0.height > $1.height }
    }
}
