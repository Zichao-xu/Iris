import XCTest
import Foundation
import CASSBridge
@testable import Iris

@MainActor
final class SubtitleSystemTests: XCTestCase {
    private let header = """
    [Script Info]
    ScriptType: v4.00+
    PlayResX: 1920
    PlayResY: 1080
    [V4+ Styles]
    Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
    Style: Default,Helvetica Neue,48,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,0,2,40,40,40,1
    [Events]
    Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

    """
    private func ass(_ body: String = "你好") -> Data {
        Data((header + "Dialogue: 0,0:00:02.00,0:00:06.00,Default,,0,0,0,," + body + "\n").utf8)
    }
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "IrisTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    private func file(_ bytes: Data, name: String = "movie.ass", at root: URL) throws -> URL {
        let url = root.appending(path: name); try bytes.write(to: url); return url
    }

    func testASSTimingEditPreservesEffectsFontsAttachmentsAndLineEndings() throws {
        let source = header + "Dialogue: 0,0:00:02.00,0:00:06.00,Default,,0,0,0,,{\\move(10,20,30,40)\\t(0,1000,\\frz90)\\k20}歌詞,含逗号\n[Fonts]\nfontname: embedded.ttf\nENCODED_FONT_BYTES\n[Graphics]\nfilename: picture\nUNCHANGED\n"
        let original = Data([0xEF,0xBB,0xBF]) + Data(source.replacingOccurrences(of: "\n", with: "\r\n").utf8)
        let doc = try SubtitleDocument(data: original, extension: "ass")
        let shifted = try doc.shifted(by: 12_000)
        let expected = Data([0xEF,0xBB,0xBF]) + Data(source.replacingOccurrences(of: "0:00:02.00", with: "0:00:14.00").replacingOccurrences(of: "0:00:06.00", with: "0:00:18.00").replacingOccurrences(of: "\n", with: "\r\n").utf8)
        XCTAssertEqual(shifted, expected)
        XCTAssertEqual(try doc.shifted(by: 0), original)
        XCTAssertEqual(doc.requiredFonts, ["Helvetica Neue"])
    }
    func testReorderedASSFieldsAndLegacySSAStayIntact() throws {
        for ext in ["ass", "ssa"] {
            let source = "[Script Info]\n[V4 Styles]\nFormat: Name, Fontname, Fontsize\nStyle: A,FontA,20\n[Events]\nFormat: Start, End, Layer, Style, Text\nDialogue: 0:00:02.00,0:00:06.00,0,A,{\\fnSubsetName}text,comma\n"
            let doc = try SubtitleDocument(data: Data(source.utf8), extension: ext)
            let shifted = String(decoding: try doc.shifted(by: -500), as: UTF8.self)
            XCTAssertTrue(shifted.contains("0:00:01.50,0:00:05.50,0,A,{\\fnSubsetName}text,comma"))
            XCTAssertEqual(doc.requiredFonts, ["FontA", "SubsetName"])
        }
    }
    func testSRTShiftPreservesTextAndEncoding() throws {
        let source = "1\r\n00:00:02,000 --> 00:00:06,500\r\n<i>你好</i>\r\n世界\r\n"
        let data = Data([0xFF,0xFE]) + source.data(using: .utf16LittleEndian)!
        let doc = try SubtitleDocument(data: data, extension: "srt")
        let expected = Data([0xFF,0xFE]) + source.replacingOccurrences(of:"00:00:02,000",with:"00:00:01,750").replacingOccurrences(of:"00:00:06,500",with:"00:00:06,250").data(using:.utf16LittleEndian)!
        XCTAssertEqual(try doc.shifted(by: -250), expected)
        XCTAssertTrue(String(decoding: doc.rendererData(), as: UTF8.self).contains("{\\i1}你好{\\i0}\\N世界"))
    }
    func testFontSubsetLabelsDoNotRewriteOriginalFontReferences() throws {
        let data=Data(("; Font Subset: ABCD1234 - Original Font\n"+String(decoding:ass(),as:UTF8.self).replacingOccurrences(of:"Helvetica Neue",with:"ABCD1234")).utf8)
        let doc=try SubtitleDocument(data:data,extension:"ass")
        XCTAssertEqual(doc.fontDisplayNames["ABCD1234"],"Original Font（配套子集字体）")
        XCTAssertEqual(doc.requiredFonts,["ABCD1234"])
        XCTAssertEqual(try doc.shifted(by:0),data)
        XCTAssertTrue(String(decoding:doc.rendererData(),as:UTF8.self).contains("ABCD1234"))
    }
    func testMalformedAndNegativeTimingFailWithoutChangingSource() throws {
        let bytes = ass()
        let doc = try SubtitleDocument(data: bytes, extension: "ass")
        XCTAssertThrowsError(try doc.shifted(by: -3000))
        XCTAssertEqual(doc.original, bytes)
        XCTAssertThrowsError(try SubtitleDocument(data: Data("1\n00:00:bad --> 00:00:03,000\ntext".utf8), extension:"srt"))
        XCTAssertThrowsError(try SubtitleDocument(data: Data((header+"Dialogue: missing,time").utf8), extension:"ass"))
    }
    func testLibraryDeduplicatesAndSurvivesMovingOriginalAndRelaunch() async throws {
        let directory = try root(), library = SubtitleLibrary(root: directory)
        let a = try await library.importSubtitle(data: ass(), name: "original.ass", extension: "ass")
        let b = try await library.importSubtitle(data: ass(), name: "renamed.ass", extension: "ass")
        XCTAssertEqual(a.id,b.id)
        let context = SubtitleContext(discFingerprint:"disc-A", titleIndex:2, durationMilliseconds:90000)
        try await library.remember(assetID:a.id,context:context,delay:12000)
        let reloaded = SubtitleLibrary(root: directory)
        let snapshot = try await reloaded.snapshot()
        XCTAssertEqual(snapshot.assets.count,1)
        XCTAssertEqual(snapshot.bindings.first?.delayMilliseconds,12000)
        let managed = await reloaded.url(for:a)
        XCTAssertEqual(try Data(contentsOf:managed),ass())
    }
    func testBindingSeparatesDiscEditionsAndTitles() async throws {
        let library = SubtitleLibrary(root:try root())
        let asset = try await library.importSubtitle(data:ass(),name:"A.ass",extension:"ass")
        for (fingerprint,title) in [("edition1",1),("edition1",2),("edition2",1)] {
            try await library.remember(assetID:asset.id,context:.init(discFingerprint:fingerprint,titleIndex:title,durationMilliseconds:100000),delay:Int64(title)*500)
        }
        var snapshot = try await library.snapshot()
        XCTAssertEqual(snapshot.bindings.count,3)
        try await library.forget(context:.init(discFingerprint:"edition1",titleIndex:1,durationMilliseconds:100000))
        snapshot = try await library.snapshot()
        XCTAssertEqual(snapshot.bindings.count,2)
    }
    func testUnknownLibraryVersionIsNotOverwritten() async throws {
        let directory=try root(), bytes=Data("{\"version\":999}".utf8)
        try bytes.write(to:directory.appending(path:"library.json"))
        let library=SubtitleLibrary(root:directory)
        do { _=try await library.importSubtitle(data:ass(),name:"A.ass",extension:"ass"); XCTFail("Must reject newer index") }
        catch { XCTAssertEqual(try Data(contentsOf:directory.appending(path:"library.json")),bytes) }
    }
    func testFingerprintIndependentOfMountNameButChangesWithPlaylist() throws {
        let a=try root(), b=try root()
        for root in [a,b] {
            try FileManager.default.createDirectory(at:root.appending(path:"BDMV/PLAYLIST"),withIntermediateDirectories:true)
            try Data("INDEX".utf8).write(to:root.appending(path:"BDMV/index.bdmv"))
            try Data("MOVIE".utf8).write(to:root.appending(path:"BDMV/MovieObject.bdmv"))
            try Data("PLAYLIST".utf8).write(to:root.appending(path:"BDMV/PLAYLIST/00001.mpls"))
        }
        XCTAssertEqual(try DiscFingerprint.identify(at:a),try DiscFingerprint.identify(at:b))
        try Data("OTHER EDITION".utf8).write(to:b.appending(path:"BDMV/PLAYLIST/00001.mpls"))
        XCTAssertNotEqual(try DiscFingerprint.identify(at:a),try DiscFingerprint.identify(at:b))
        try FileManager.default.removeItem(at:b.appending(path:"BDMV/index.bdmv"))
        XCTAssertThrowsError(try DiscFingerprint.identify(at:b))
    }
    func testMergeRequiresConfirmedOffsetsAndPreservesFontNames() throws {
        let directory=try root()
        let first=try file(ass("one"),name:"one.ass",at:directory),second=try file(ass("two"),name:"two.ass",at:directory)
        let result=try SubtitleComposer.merge(urls:[first,second],offsetsMilliseconds:[0,60000])
        let merged=try SubtitleDocument(data:result.0,extension:"ass")
        XCTAssertEqual(merged.eventCount,2)
        XCTAssertTrue(merged.text.contains("0:01:02.00,0:01:06.00"))
        XCTAssertTrue(merged.text.contains("Helvetica Neue"))
        XCTAssertThrowsError(try SubtitleComposer.merge(urls:[first,second],offsetsMilliseconds:[0]))
        XCTAssertThrowsError(try SubtitleComposer.merge(urls:[first,second],offsetsMilliseconds:[10,0]))
    }
    func testMergeRejectsConflictingStylesInsteadOfSilentlyChangingAppearance() throws {
        let directory=try root()
        let first=try file(ass(),name:"one.ass",at:directory)
        let other=Data(String(decoding:ass(),as:UTF8.self).replacingOccurrences(of:"Helvetica Neue,48",with:"Helvetica Neue,64").utf8)
        let second=try file(other,name:"two.ass",at:directory)
        XCTAssertThrowsError(try SubtitleComposer.merge(urls:[first,second],offsetsMilliseconds:[0,60000]))
        for property in ["WrapStyle: 2", "ScaledBorderAndShadow: no", "YCbCr Matrix: TV.709"] {
            let changed = Data(String(decoding: ass(), as: UTF8.self).replacingOccurrences(of: "ScriptType: v4.00+", with: "ScriptType: v4.00+\n" + property).utf8)
            let differentScript = try file(changed, name: "script.ass", at: directory)
            XCTAssertThrowsError(try SubtitleComposer.merge(urls: [first, differentScript], offsetsMilliseconds: [0,60000]))
        }
    }
    func testNativeASSRendererProducesColoredVectorDrawingAndAnimation() async throws {
        let renderer=ASSSubtitleRenderer(), fonts=try root()
        let token=try await renderer.prepare(data:ass("{\\an7\\move(20,20,500,20)\\p1\\1c&H0000FF&}m 0 0 l 80 0 80 40 0 40"),fontsDirectory:fonts)
        let a=try await renderer.render(token:token,width:1920,height:1080,milliseconds:3000)
        let b=try await renderer.render(token:token,width:1920,height:1080,milliseconds:4000)
        let bitmap=try XCTUnwrap(a.bitmap)
        XCTAssertGreaterThan(bitmap.width,0)
        XCTAssertNotEqual(bitmap.x,b.bitmap?.x)
        XCTAssertLessThanOrEqual(a.nextUpdateMilliseconds,3041)
        XCTAssertTrue(stride(from:0,to:bitmap.bytes.count,by:4).contains { bitmap.bytes[$0]>200 && bitmap.bytes[$0+1]<30 && bitmap.bytes[$0+2]<30 })
        await renderer.discard(token)
    }
    func testStaticSubtitlesReuseBitmapAndScheduleOnlyEventBoundaries() async throws {
        let renderer=ASSSubtitleRenderer(), token=try await renderer.prepare(data:ass(),fontsDirectory:try root())
        let first=try await renderer.render(token:token,width:1920,height:1080,milliseconds:3000)
        let second=try await renderer.render(token:token,width:1920,height:1080,milliseconds:3100)
        XCTAssertNotNil(first.bitmap)
        XCTAssertFalse(second.changed)
        XCTAssertEqual(second.nextUpdateMilliseconds,6000)
        let end=try await renderer.render(token:token,width:1920,height:1080,milliseconds:7000)
        XCTAssertNil(end.bitmap)
        XCTAssertEqual(end.nextUpdateMilliseconds,Int64.max)
        await renderer.discard(token)
    }
    func testSRTUsesSameRendererAndDoesNotLoseBilingualText() async throws {
        let doc=try SubtitleDocument(data:Data("1\n00:00:02,000 --> 00:00:06,000\n你好\nこんにちは\n".utf8),extension:"srt")
        let renderer=ASSSubtitleRenderer(),token=try await renderer.prepare(data:doc.rendererData(),fontsDirectory:try root())
        let frame=try await renderer.render(token:token,width:1920,height:1080,milliseconds:3000)
        XCTAssertNotNil(frame.bitmap)
        await renderer.discard(token)
    }
    func testClockStopsOnPauseAndBoundsStalledInterpolation() {
        let sample=PlaybackSnapshot(timeMilliseconds:1000,sampledAt:10,isPlaying:true,isContent:true,titleIndex:2,durationMilliseconds:10000)
        XCTAssertEqual(sample.time(at:10.1),1099,accuracy:1)
        XCTAssertEqual(sample.time(at:1000),1300)
        XCTAssertEqual(sample.paused(at:1200).time(at:1000),1200)
    }
    func testMissingFontIsReportedInsteadOfAssumingSilentFallbackIsExact() {
        XCTAssertEqual(SubtitleFonts.missing(["Iris-font-that-does-not-exist"],imported:[]),["Iris-font-that-does-not-exist"])
        XCTAssertTrue(SubtitleFonts.missing(["Helvetica Neue"],imported:[]).isEmpty)
    }
    func testConfiguredRealSubtitleRenderingAndCost() async throws {
        guard let path=ProcessInfo.processInfo.environment["IRIS_TEST_SUBTITLE"] else { throw XCTSkip("Set a real subtitle fixture") }
        let start=Date(),doc=try SubtitleDocument(url:URL(fileURLWithPath:path))
        let renderer=ASSSubtitleRenderer(),token=try await renderer.prepare(data:doc.rendererData(),fontsDirectory:try root())
        let prepared=Date().timeIntervalSince(start)
        var updates=0
        let renderStart=Date()
        for frame in 0..<120 {
            let result=try await renderer.render(token:token,width:3840,height:1632,milliseconds:Int64((79*60+32)*1000+frame*41))
            if result.changed { updates+=1 }
        }
        print("SUBTITLE_BENCHMARK events=\(doc.eventCount) prepare_seconds=\(prepared) 4K_frames=120 changed_bitmaps=\(updates) mean_render_ms=\(Date().timeIntervalSince(renderStart)*1000/120)")
        XCTAssertGreaterThan(doc.eventCount,0)
        XCTAssertGreaterThan(updates,0)
        await renderer.discard(token)
    }

    func testLegacyLibraryIsCopiedOnceAndNeverOverwritesTheCurrentOne() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "IrisTests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let legacy = base.appending(path: "BDMenuPlayer/SubtitleLibrary"), current = base.appending(path: "Iris/SubtitleLibrary")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: legacy.appending(path: "library.json"))
        _ = SubtitleStorage.adoptLegacyLibrary(from: legacy, to: current)
        XCTAssertEqual(try String(contentsOf: current.appending(path: "library.json"), encoding: .utf8), "old")
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path))
        try Data("new".utf8).write(to: current.appending(path: "library.json"))
        _ = SubtitleStorage.adoptLegacyLibrary(from: legacy, to: current)
        XCTAssertEqual(try String(contentsOf: current.appending(path: "library.json"), encoding: .utf8), "new")
    }
}
