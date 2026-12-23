import Foundation

public struct SourceEntry: Hashable, Sendable, Identifiable {
    public let name: String
    public let isDirectory: Bool
    public let size: Int64
    public var id: String { name }
    /// A transport stream that plays on its own, without its disc.
    public var isVideo: Bool { !isDirectory && ["m2ts", "mts", "ts"].contains((name as NSString).pathExtension.lowercased()) }
    public init(name: String, isDirectory: Bool, size: Int64 = 0) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
    }
}

public protocol DiscFile: AnyObject, Sendable {
    var size: Int64 { get }
    /// Blocks. 0 at the end, throws when the data can't be had.
    func read(at offset: Int64, into buffer: UnsafeMutableRawBufferPointer) throws -> Int
    func close()
}

/// Only reads the player is waiting for, excluding speculative prefetch.
public enum SourceReadState: Sendable, Equatable {
    case ready, waiting, failed
}

/// The folder that holds `BDMV`. A NAS share today; a media server's disc later.
public protocol DiscSource: Sendable {
    var readState: SourceReadState { get }
    /// Blocks. nil when there is no such directory.
    func list(_ path: String) -> [SourceEntry]?
    /// Blocks. nil when there is no such file.
    func open(_ path: String) -> DiscFile?
    /// Fails what is being waited for, so a player can close at once.
    func cancel()
}

public extension DiscSource {
    var readState: SourceReadState { .ready }
}

public struct LocalDiscSource: DiscSource {
    let root: URL
    public init(root: URL) { self.root = root }

    public func list(_ path: String) -> [SourceEntry]? {
        let items = try? FileManager.default.contentsOfDirectory(at: root.appending(path: path), includingPropertiesForKeys: [.isDirectoryKey])
        return items?.map { SourceEntry(name: $0.lastPathComponent, isDirectory: (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false) }
    }
    public func open(_ path: String) -> DiscFile? { LocalFile(root.appending(path: path)) }
    public func cancel() {}
}

private final class LocalFile: DiscFile, @unchecked Sendable {
    let size: Int64
    private let descriptor: Int32
    init?(_ url: URL) {
        descriptor = Darwin.open(url.path, O_RDONLY)
        var info = stat()
        guard descriptor >= 0, fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        size = info.st_size
    }
    func read(at offset: Int64, into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        let count = pread(descriptor, buffer.baseAddress, buffer.count, offset)
        if count < 0 { throw POSIXError(.EIO) }
        return count
    }
    func close() { Darwin.close(descriptor) }
}
