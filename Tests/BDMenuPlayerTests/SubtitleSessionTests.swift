import Foundation
import XCTest
@testable import BDMenuPlayer

private actor TestRenderer: SubtitleRendering {
    var delay: Duration = .zero
    var fail = false
    var renderCount = 0
    var states = Set<UUID>()
    func configure(delay: Duration = .zero, fail: Bool = false) { self.delay=delay;self.fail=fail }
    func prepare(data: Data, fontsDirectory: URL) async throws -> UUID {
        if delay > .zero { try await Task.sleep(for:delay) }
        if fail { throw ASSSubtitleRenderer.Failure.load }
        let token=UUID(); states.insert(token); return token
    }
    func render(token: UUID, width: Int, height: Int, milliseconds: Int64, frameInterval: Int) throws -> SubtitleRenderResult {
        guard states.contains(token) else { throw ASSSubtitleRenderer.Failure.load }
        renderCount+=1
        return .init(changed:true,bitmap:SubtitleBitmap(bytes:Data([255,255,255,255]),x:0,y:0,width:1,height:1,canvasWidth:width,canvasHeight:height),nextUpdateMilliseconds:Int64.max)
    }
    func discard(_ token: UUID) { states.remove(token) }
}

@MainActor
final class SubtitleSessionTests: XCTestCase {
    private let fixture = Data("1\n00:00:02,000 --> 00:00:06,000\n你好\n".utf8)
    private func root() throws -> URL {
        let directory=FileManager.default.temporaryDirectory.appending(path:"BDMenuSession-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        addTeardownBlock { try? FileManager.default.removeItem(at:directory) }
        return directory
    }
    private func finish(_ session: SubtitleSession) async throws {
        let deadline=Date().addingTimeInterval(3)
        while session.isBusy && Date()<deadline { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertFalse(session.isBusy)
    }
    private func disc(_ fingerprint: String) -> DiscVolume {
        .init(id:URL(fileURLWithPath:"/Volumes/BDROM"),mountURL:URL(fileURLWithPath:"/Volumes/BDROM"),fingerprint:fingerprint,volumeName:"Fixture",info:.failed(name:"Fixture",message:""))
    }
    private func sample(title: Int = 2, playing: Bool = false, content: Bool = true) -> PlaybackSnapshot {
        .init(timeMilliseconds:3000,sampledAt:ProcessInfo.processInfo.systemUptime,isPlaying:playing,isContent:content,titleIndex:title,durationMilliseconds:120000)
    }
    private func ready() async throws -> (SubtitleSession,SubtitleAsset,URL,TestRenderer) {
        let directory=try root(),library=SubtitleLibrary(root:directory),renderer=TestRenderer()
        let asset=try await library.importSubtitle(data:fixture,name:"Original.srt",extension:"srt")
        let session=SubtitleSession(library:library,renderer:renderer)
        session.updateClock(sample(),disc:disc("edition1"))
        session.setViewport(width:1920,height:1080)
        session.use(asset)
        try await finish(session)
        return (session,asset,directory,renderer)
    }
    func testSuccessfulExportCommitsFileTrackAndZeroDelayTogether() async throws {
        let (session,original,directory,_)=try await ready()
        session.adjustDelay(by:12000)
        let destination=directory.appending(path:"Calibrated.srt")
        session.exportAndUse(to:destination)
        try await finish(session)
        XCTAssertNil(session.error)
        XCTAssertEqual(session.delayMilliseconds,0)
        XCTAssertEqual(session.asset?.name,"Calibrated.srt")
        XCTAssertTrue(String(decoding:try Data(contentsOf:destination),as:UTF8.self).contains("00:00:14,000 --> 00:00:18,000"))
        let source=await session.library.url(for:original)
        XCTAssertEqual(try Data(contentsOf:source),fixture)
        let snapshot=try await session.library.snapshot()
        XCTAssertEqual(snapshot.bindings.first?.assetID,session.asset?.id)
        XCTAssertEqual(snapshot.bindings.first?.delayMilliseconds,0)
    }
    func testExportWriteFailureKeepsExistingSubtitleAndDelay() async throws {
        let (session,original,directory,_)=try await ready()
        session.adjustDelay(by:12000)
        session.exportAndUse(to:directory.appending(path:"missing-folder/Calibrated.srt"))
        try await finish(session)
        XCTAssertNotNil(session.error)
        XCTAssertEqual(session.asset?.id,original.id)
        XCTAssertEqual(session.delayMilliseconds,12000)
        XCTAssertNotNil(session.bitmap)
    }
    func testReplacementKeepsPreviousBitmapWhilePreparingAndRollsBackOnRendererFailure() async throws {
        let (session,original,_,renderer)=try await ready()
        session.adjustDelay(by:500)
        await renderer.configure(delay:.milliseconds(150),fail:true)
        session.use(original)
        XCTAssertNotNil(session.bitmap)
        XCTAssertEqual(session.delayMilliseconds,500)
        try await finish(session)
        XCTAssertNotNil(session.error)
        XCTAssertEqual(session.asset?.id,original.id)
        XCTAssertEqual(session.delayMilliseconds,500)
    }
    func testClearCancelsAnInFlightReplacement() async throws {
        let (session,original,_,renderer)=try await ready()
        await renderer.configure(delay:.milliseconds(150))
        session.use(original)
        session.clear()
        try await Task.sleep(for:.milliseconds(250))
        XCTAssertNil(session.asset)
        XCTAssertNil(session.bitmap)
        XCTAssertEqual(session.delayMilliseconds,0)
    }
    func testRememberedCalibrationRestoresOnlyExactDiscAndTitle() async throws {
        let (session,_,directory,_)=try await ready()
        session.adjustDelay(by:12000);session.rememberCalibration();try await finish(session)
        let library=SubtitleLibrary(root:directory),restored=SubtitleSession(library:library,renderer:TestRenderer())
        try await Task.sleep(for:.milliseconds(30))
        restored.updateClock(sample(),disc:disc("edition1"));restored.setViewport(width:1920,height:1080)
        try await finish(restored)
        XCTAssertEqual(restored.delayMilliseconds,12000)
        XCTAssertNotNil(restored.asset)
        restored.updateClock(sample(title:3),disc:disc("edition1"))
        XCTAssertNil(restored.asset)
        restored.updateClock(sample(),disc:disc("edition2"))
        XCTAssertNil(restored.asset)
    }
    func testMenuHidesOverlayAndPauseStopsRenderWork() async throws {
        let (session,_,_,renderer)=try await ready()
        try await Task.sleep(for:.milliseconds(30))
        let before=await renderer.renderCount
        try await Task.sleep(for:.milliseconds(100))
        let after=await renderer.renderCount
        XCTAssertEqual(before,after)
        session.updateClock(sample(content:false),disc:disc("edition1"))
        XCTAssertNil(session.bitmap)
        XCTAssertNotNil(session.asset)
        session.updateClock(sample(),disc:disc("edition1"))
        try await Task.sleep(for:.milliseconds(30))
        XCTAssertNotNil(session.bitmap)
    }
    func testTitleChangeDuringFirstLoadCannotAttachToWrongContent() async throws {
        let directory=try root(),library=SubtitleLibrary(root:directory),renderer=TestRenderer()
        let asset=try await library.importSubtitle(data:fixture,name:"Original.srt",extension:"srt")
        let session=SubtitleSession(library:library,renderer:renderer)
        session.updateClock(sample(),disc:disc("edition1"))
        await renderer.configure(delay:.milliseconds(150))
        session.use(asset)
        session.updateClock(sample(title:3),disc:disc("edition1"))
        try await finish(session)
        XCTAssertNil(session.asset)
        XCTAssertNil(session.bitmap)
    }
    func testNegativeExportDoesNotWriteOrSwitch() async throws {
        let (session,original,directory,_)=try await ready()
        session.adjustDelay(by:-3000)
        let target=directory.appending(path:"invalid.srt")
        session.exportAndUse(to:target);try await finish(session)
        XCTAssertFalse(FileManager.default.fileExists(atPath:target.path))
        XCTAssertEqual(session.asset?.id,original.id)
        XCTAssertEqual(session.delayMilliseconds,-3000)
        XCTAssertNotNil(session.error)
    }
}
