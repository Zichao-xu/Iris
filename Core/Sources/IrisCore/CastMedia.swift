import Foundation

/// The renderer never receives a NAS URL, account, password or directory listing.
public struct CastMedia: Sendable {
    let client: WebDAVClient
    let file: URL
    public var suffix: String { file.pathExtension.lowercased() }
    public func size() async throws -> Int64 {
        let (_, total) = try await client.range(file, 0, 1)
        guard total > 0 else { throw WebDAVError.notFound }
        return total
    }
    public func read(_ range: Range<Int64>, total: Int64) async throws -> Data {
        try Task.checkCancellation()
        guard range.lowerBound >= 0, range.upperBound <= total, !range.isEmpty else { throw URLError(.badServerResponse) }
        let length = Int(min(Int64(RemoteFile.chunk), range.upperBound - range.lowerBound))
        let (bytes, size) = try await client.range(file, range.lowerBound, length)
        guard size == total, bytes.count == length else { throw URLError(.badServerResponse) }
        return bytes
    }

    public static func bytes(_ value: String?, total: Int64) -> Range<Int64>? {
        guard total > 0 else { return nil }
        guard let value else { return 0..<total }
        let parts = value.lowercased().split(separator: "=", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "bytes" else { return nil }
        let pair = parts[1].split(separator: "-", omittingEmptySubsequences: false)
        guard pair.count == 2, pair.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        if pair[0].isEmpty {
            guard let last = Int64(pair[1]), last > 0 else { return nil }
            return max(0, total - last)..<total
        }
        guard let start = Int64(pair[0]), start < total else { return nil }
        if pair[1].isEmpty { return start..<total }
        guard let end = Int64(pair[1]), end >= start else { return nil }
        return start..<(min(total - 1, end) + 1)
    }
}
