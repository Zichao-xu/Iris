import Foundation
import Testing
@testable import IrisCore

@Test func rendererReadsOnlyRequestedBytes() {
    #expect(CastMedia.bytes(nil, total: 80) == 0..<80)
    #expect(CastMedia.bytes("bytes=3-9", total: 80) == 3..<10)
    #expect(CastMedia.bytes("bytes=3-", total: 80) == 3..<80)
    #expect(CastMedia.bytes("bytes=-20", total: 80) == 60..<80)
    #expect(CastMedia.bytes("bytes=70-9223372036854775807", total: 80) == 70..<80)
    for invalid in ["bytes=2-1", "bytes=80-", "bytes=0-1,3-5", "bytes=-0", "items=4-5", "bytes=+5-", "bytes=--"] {
        #expect(CastMedia.bytes(invalid, total: 80) == nil)
    }
}

@MainActor @Test(.enabled(if: discs != nil)) func castReadsTheOriginalFileAndRejectsSizeChanges() async throws {
    let server = try Server(try #require(discs))
    let client = server.client()
    defer { client.invalidate() }
    let media = WebDAVDiscSource(client: client, path: "/disc-subs").castMedia("BDMV/STREAM/00001.m2ts")
    let size = try await media.size()
    let data = try await media.read((size-192)..<size, total: size)
    #expect(data.count == 192)
    await #expect(throws: (any Error).self) { try await media.read(0..<1, total: size+1) }
}
