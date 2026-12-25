import Foundation
import Testing
@testable import IrisCore

@Test func subtitleSearchPrivacy() {
    #expect(SubtitleSearch.suggestion("作品名.mkv") == "作品名")
    for name in ["00001.m2ts", "/NAS/片名", "https://example.org", "a@b", "NAS\\片名"] {
        #expect(SubtitleSearch.suggestion(name).isEmpty)
    }
    for url in ["http://storage.animetosho.net", "https://storage.animetosho.net.local", "https://a@feed.animetosho.net", "https://feed.animetosho.net:444"] {
        #expect(!SubtitleSearch.allowed(URL(string: url)!))
    }
}

@Test func filterAndDecodeSubtitles() throws {
    let json = #"{"files":[{"filename":"a.mkv","attachments":[{"id":1,"type":"subtitle","info":{"language_code":"eng","format":"ASS"},"url":"https://storage.animetosho.net/attachments/a.xz"}]}]}"#
    #expect(try SubtitleSearch.parse(Data(json.utf8)).count == 1)
    for (key, value) in [("ASS", "exe"), ("subtitle", "font"), ("https:", "http:"), ("a.xz","a.zip")] {
        #expect(try SubtitleSearch.parse(Data(json.replacingOccurrences(of: key, with: value).utf8)).isEmpty)
    }
    let packed = Data(base64Encoded: "/Td6WFoAAATm1rRGAgAhARYAAAB0L+Wj4AA0ADJdABiCglwMavrxmpZaa/GhDppK47P7lMZ5memtPOiW9XSzuJmDFSjOcDDswXHPktY9NgAAAAAACjN7mUhppoQAAU41gxPPGB+2830BAAAAAARZWg==")!
    #expect(try SubtitleSearch.unpack(packed).count == 53)
    #expect(throws: URLError.self) { try SubtitleSearch.unpack(Data(packed.prefix(50))) }
    #expect(throws: URLError.self) { try SubtitleSearch.unpack(Data(packed.dropLast())) }
}

@Test func avoidWrongEpisodeAndAmbiguousReleases() {
    let first = SubtitleSearch.Release(id: 1, title: "TEST.S01E01.mkv")
    let next = SubtitleSearch.Release(id: 2, title: "TEST S01E02")
    let duplicate = SubtitleSearch.Release(id: 3, title: "test_s01e01.ts")
    #expect(SubtitleSearch.exactRelease([first, next], for: "Test S01E01")?.id == 1)
    #expect(SubtitleSearch.exactRelease([first, next], for: "Test") == nil)
    #expect(SubtitleSearch.exactRelease([first, duplicate], for: "Test S01E01") == nil)
}
