import Foundation
import CryptoKit

/// Reads only navigation metadata, never hashes movie streams or trusts a
/// mount path/volume label as a permanent disc identity. Incomplete reads fail.
enum DiscFingerprint {
    static func identify(at root: URL) throws -> String {
        let base = root.appending(path: "BDMV")
        let playlist = base.appending(path: "PLAYLIST")
        let names = try FileManager.default.contentsOfDirectory(atPath: playlist.path)
            .filter { $0.lowercased().hasSuffix(".mpls") }.sorted()
        guard !names.isEmpty else { throw SubtitleDocument.Failure.unreadable }
        var hasher = SHA256()
        // Keeps the old app name on purpose: changing it orphans every saved subtitle match.
        hasher.update(data: Data("BDMenuPlayer-disc-v1\0".utf8))
        for relative in ["index.bdmv", "MovieObject.bdmv"] + names.map({ "PLAYLIST/" + $0 }) {
            let url = base.appending(path: relative)
            let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            hasher.update(data: Data((relative + "\0" + String(bytes.count) + "\0").utf8))
            hasher.update(data: bytes)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
