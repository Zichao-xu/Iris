import Foundation
import Testing
@testable import IrisCore

final class Server {
    let process = Process()
    let url: URL
    init(_ root: URL, delay: Int = 0) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "webdav.py")
        process.arguments = [script.path, root.path, String(delay)]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let port = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        url = URL(string: "http://127.0.0.1:\(port)/")!
    }
    deinit { process.terminate() }
    func client(_ password: String = "iris") -> WebDAVClient { WebDAVClient(server: .init(url: url, user: "iris"), password: password) }
}

func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "iris-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@Suite struct WebDAVTests {
    @Test func onlyExposeDirectPlayForAnUnambiguousOpticalShare() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try Server(root)
        let client = server.client()
        defer { client.invalidate() }
        func mount() async throws -> String? {
            let entries = try await client.list("")
            return await WebDAVDiscSource.mountedDisc(in: entries, client: client)
        }
        let disc = root.appending(path: "测试光盘 #1")
        try FileManager.default.createDirectory(at: disc, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appending(path: ".iris-subtitles"), withIntermediateDirectories: true)
        #expect(try await mount() == nil)
        try FileManager.default.createDirectory(at: disc.appending(path: "BDMV"), withIntermediateDirectories: true)
        #expect(try await mount() == "/测试光盘 #1")
        let file = root.appending(path: "片段.m2ts")
        try Data([1]).write(to: file)
        #expect(try await mount() == nil)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: root.appending(path: "另一张碟"), withIntermediateDirectories: true)
        #expect(try await mount() == nil)
        try FileManager.default.removeItem(at: root.appending(path: "另一张碟"))
        try FileManager.default.removeItem(at: root.appending(path: ".iris-subtitles"))
        #expect(try await mount() == nil)
    }

    @Test func listsNamesThatNeedEscaping() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "蓝光 #1 & 50%/BDMV"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appending(path: "蓝光 #1 & 50%/a b.txt"))
        let server = try Server(root)
        #expect(try await server.client().list("") == [SourceEntry(name: "蓝光 #1 & 50%", isDirectory: true)])
        #expect(try await server.client().list("/蓝光 #1 & 50%") == [.init(name: "BDMV", isDirectory: true), .init(name: "a b.txt", isDirectory: false, size: 1)])
    }

    @Test func saysWhyItCannotConnect() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try Server(root)
        await #expect(throws: WebDAVError.unauthorized) { try await server.client("wrong").list("") }
        await #expect(throws: WebDAVError.notFound) { try await server.client().list("nothing") }
    }

    @Test func readsExactlyTheFileThroughFailures() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        var bytes = Data(count: 7_654_321)
        bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        try bytes.write(to: root.appending(path: "flaky.bin"))
        let server = try Server(root)
        let file = try #require(WebDAVDiscSource(client: server.client(), path: "").open("flaky.bin"))
        #expect(file.size == Int64(bytes.count))
        func read(_ offset: Int, _ count: Int) throws -> Data {
            var data = Data(count: count), done = 0
            while done < count {
                let n = try data.withUnsafeMutableBytes { try file.read(at: Int64(offset + done), into: .init(rebasing: $0[done...])) }
                if n == 0 { break }
                done += n
            }
            return data.prefix(done)
        }
        for (offset, count) in [(6_000_000, 500_000), (0, 7_654_321), (1_048_570, 12), (7_654_000, 4096), (3_000_000, 1)] {
            #expect(try read(offset, count) == bytes[offset..<min(offset + count, bytes.count)])
        }
        file.close()
    }

    @Test func cancelReleasesAWaitingRead() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(count: 5_000_000).write(to: root.appending(path: "a"))
        let server = try Server(root, delay: 1500)
        let source = WebDAVDiscSource(client: server.client(), path: "")
        let start = Date()
        let opened = Task.detached { source.open("a") == nil }
        try await Task.sleep(for: .milliseconds(200))
        source.cancel()
        #expect(await opened.value)
        #expect(Date().timeIntervalSince(start) < 1)
        #expect(source.readState == .ready)
    }

    @Test func timeoutReleasesDemandWithoutRepeatingTheWait() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(count: RemoteFile.chunk * 2).write(to: root.appending(path: "stalled.m2ts"))
        let server = try Server(root)
        let client = WebDAVClient(server: .init(url: server.url, user: "iris"), password: "iris", timeout: 0.75)
        defer { client.invalidate() }
        let source = WebDAVDiscSource(client: client, path: "")
        #expect(source.open("optional") == nil)
        #expect(source.readState == .ready)
        let file = try #require(source.open("stalled.m2ts"))
        defer { file.close() }
        let start = Date()
        let task = Task.detached {
            var data = Data(count: 1)
            return try? data.withUnsafeMutableBytes { try file.read(at: Int64(RemoteFile.chunk), into: $0) }
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(source.readState == .waiting)
        #expect(await task.value == nil)
        #expect(Date().timeIntervalSince(start) < 2)
        #expect(source.readState == .failed)
    }

    @Test func retryProbesTheFirstBlockOfANewClip() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(count: 1024).write(to: root.appending(path: "offline.m2ts"))
        let server = try Server(root)
        let source = WebDAVDiscSource(client: server.client(), path: "")
        #expect(source.open("offline.m2ts") == nil)
        #expect(source.readState == .failed)
        await #expect(throws: WebDAVError.self) { try await source.checkFailedBlock() }
        try Data().write(to: root.appending(path: "repaired"))
        #expect(try await source.checkFailedBlock())
    }

    @Test func incompleteRangesAreNotEndOfFile() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(count: RemoteFile.chunk * 2).write(to: root.appending(path: "short.m2ts"))
        let server = try Server(root)
        let source = WebDAVDiscSource(client: server.client(), path: "")
        let file = try #require(source.open("short.m2ts"))
        defer { file.close() }
        var data = Data(count: 1)
        #expect(throws: URLError.self) {
            try data.withUnsafeMutableBytes { try file.read(at: Int64(RemoteFile.chunk), into: $0) }
        }
        #expect(source.readState == .failed)
        await #expect(throws: URLError.self) { try await source.checkFailedBlock() }
        try Data().write(to: root.appending(path: "repaired"))
        #expect(try await source.checkFailedBlock())
        try Data(count: RemoteFile.chunk * 3).write(to: root.appending(path: "short.m2ts"))
        #expect(try await !source.checkFailedBlock())
    }

    @Test(.enabled(if: discs != nil)) func menuDiscPlaysOverTheNetwork() async throws {
        let server = try Server(discs!, delay: 30)
        let reader = Reader(WebDAVDiscSource(client: server.client(), path: "/disc-menu"))
        #expect(await reader.wait(8) { reader.session.state.menu_visible == 1 && reader.session.overlay() != nil })
        reader.session.tap(x: 220, y: 210)
        #expect(await reader.wait { reader.seen.count == 2 && reader.seen[1].data.count > 1_000_000 })
        #expect(reader.session.state.title == 1)
        reader.session.close()
    }
}

@Test func bufferReportsContiguousDataAndDropsDistantWindow() async throws {
    let root = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let chunk = RemoteFile.chunk
    try Data(count: chunk * 10).write(to: root.appending(path: "video.m2ts"))
    let server = try Server(root)
    let client = server.client()
    defer { client.invalidate() }
    let source = WebDAVDiscSource(client: client, path: "")
    source.setAheadMiB(0)
    let file = try #require(source.open("video.m2ts"))
    defer { file.close() }
    var bytes = Data(count: 64)
    func read(_ index: Int) throws {
        _ = try bytes.withUnsafeMutableBytes { try file.read(at: Int64(index * chunk), into: $0) }
    }
    try read(0)
    #expect(source.bufferStatus.ahead == chunk - bytes.count)
    source.setAheadMiB(2)
    for _ in 0..<100 where source.bufferStatus.ahead < 3 * chunk - bytes.count {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(source.bufferStatus.ahead == 3 * chunk - bytes.count)
    try await Task.sleep(for: .milliseconds(1050))
    #expect(source.bufferStatus.bytesPerSecond > 0)
    try await Task.sleep(for: .milliseconds(1050))
    #expect(source.bufferStatus.bytesPerSecond == 0)
    source.invalidateReadPosition()
    #expect(source.bufferStatus.ahead == 0)
    try read(0)
    source.setAheadMiB(0)
    #expect(source.bufferStatus.ahead == chunk - bytes.count)
    try read(9)
    #expect(source.bufferStatus.ahead == chunk - bytes.count)
    file.close()
    #expect(source.bufferStatus.ahead == 0)
}
