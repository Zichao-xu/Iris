import Foundation
import Combine

/// Coordinates user intent and commits prepared state in one main-actor turn.
/// Storage, rendering and playback stay separate; video is never restarted here.
@MainActor
final class SubtitleSession: ObservableObject {
    @Published private(set) var asset: SubtitleAsset?
    @Published private(set) var assets: [SubtitleAsset] = []
    @Published private(set) var delayMilliseconds: Int64 = 0
    @Published private(set) var savedDelayMilliseconds: Int64 = 0
    @Published private(set) var bitmap: SubtitleBitmap?
    @Published private(set) var aspectRatio = 16.0 / 9.0
    @Published private(set) var missingFonts: [String] = []
    @Published private(set) var isBusy = false
    @Published private(set) var error: String?
    @Published private(set) var notice: String?
    @Published private(set) var showsDelayToast = false
    @Published private(set) var context: SubtitleContext?
    let library: SubtitleLibrary
    private let renderer: any SubtitleRendering
    private var token: UUID?
    private var generation = UUID()
    private var selectedContext: SubtitleContext?
    private var discFingerprint: String?
    private var clock = PlaybackSnapshot.idle
    private var viewport = (width: 0, height: 0)
    private var renderTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var bindings: [SubtitleBinding] = []
    private var fonts: [SubtitleFontAsset] = []

    init(library: SubtitleLibrary = SubtitleLibrary(), renderer: any SubtitleRendering = ASSSubtitleRenderer()) {
        self.library = library
        self.renderer = renderer
        operation = Task { [weak self] in
            guard let self else { return }
            do { try await self.refreshLibrary() } catch { self.report(error) }
        }
    }
    isolated deinit { renderTask?.cancel(); toastTask?.cancel(); operation?.cancel() }
    var hasSubtitle: Bool { asset != nil }
    var canRemember: Bool { asset != nil && context != nil && !isBusy }
    var hasUnsavedCalibration: Bool { delayMilliseconds != savedDelayMilliseconds }
    var delayDescription: String {
        if delayMilliseconds == 0 { return "不偏移" }
        return String(format: "%@ %.2f 秒", delayMilliseconds > 0 ? "延后" : "提前", abs(Double(delayMilliseconds))/1000)
    }
    var fontDescription: String {
        guard let asset else { return "" }
        let labels = missingFonts.map { asset.fontDisplayNames?[$0] ?? $0 }.joined(separator: "、")
        if asset.embeddedFonts == true { return "字幕含有内嵌字体，由渲染引擎直接读取。外部字体检查候选：" + (missingFonts.isEmpty ? "无" : labels) + "。请在画面中核对字体效果。" }
        if !missingFonts.isEmpty { return "缺少字体：" + labels + "；暂用替代字体。" }
        return asset.requiredFonts.isEmpty ? "使用默认字体" : "所需字体已找到"
    }

    func updateClock(_ sample: PlaybackSnapshot, disc: DiscVolume?) {
        let wasContent = clock.isContent
        let wasPlaying = clock.isPlaying
        let predicted = clock.time(at: sample.sampledAt)
        clock = sample
        if discFingerprint != disc?.fingerprint {
            discFingerprint = disc?.fingerprint
            clearSelection()
            context = nil
        }
        if !sample.isContent {
            renderTask?.cancel(); renderTask = nil
            if bitmap != nil { bitmap = nil }
            return
        }
        let nextContext = disc?.fingerprint.map { SubtitleContext(discFingerprint: $0, titleIndex: sample.titleIndex, durationMilliseconds: sample.durationMilliseconds) }
        let changed = context != nextContext
        context = nextContext
        if changed {
            if let selectedContext, selectedContext != nextContext { clearSelection() }
            if asset != nil { selectedContext = nextContext }
            else if let binding = bindings.first(where: { $0.context == nextContext }), let stored = assets.first(where: { $0.id == binding.assetID }) {
                use(stored, delay: binding.delayMilliseconds, restored: true)
            }
        }
        if !wasContent || wasPlaying != sample.isPlaying || abs(predicted - sample.timeMilliseconds) > 100 || renderTask == nil {
            requestRender()
        }
    }

    func setViewport(width: Int, height: Int) {
        guard viewport.width != width || viewport.height != height else { return }
        viewport = (width, height)
        requestRender()
    }

    func importSubtitle(url: URL) {
        begin { [library] in
            let bytes = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
            return try await library.importSubtitle(data: bytes, name: url.lastPathComponent, extension: url.pathExtension)
        }
    }
    func importMerged(urls: [URL], offsets: [Int64]) {
        begin { [library] in
            let result = try await Task.detached(priority: .userInitiated) { try SubtitleComposer.merge(urls: urls, offsetsMilliseconds: offsets) }.value
            let name = urls.map { $0.deletingPathExtension().lastPathComponent }.joined(separator: " + ") + "." + result.1.rawValue
            return try await library.importSubtitle(data: result.0, name: name, extension: result.1.rawValue)
        }
    }
    func use(_ stored: SubtitleAsset, delay: Int64 = 0, restored: Bool = false) {
        begin(delay: delay, notice: restored ? "已恢复这版光盘的字幕和校准" : nil) { stored }
    }

    private func begin(delay: Int64 = 0, savedDelay: Int64? = nil, notice: String? = nil, obtain: @escaping @Sendable () async throws -> SubtitleAsset) {
        generation = UUID()
        let revision = generation
        let targetContext = context
        isBusy = true; error = nil
        operation?.cancel()
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                let obtained = try await obtain()
                let stored = try await self.library.assetWithFontLabels(obtained)
                let ready = try await self.prepare(stored, delay: delay)
                guard self.generation == revision, !Task.isCancelled else { await self.renderer.discard(ready.token); return }
                guard targetContext == nil || self.context == targetContext else {
                    await self.renderer.discard(ready.token)
                    self.isBusy = false
                    self.notice = "播放内容已变化，请重新选择字幕"
                    return
                }
                self.commit(stored, ready: ready, delay: delay, selectedContext: targetContext ?? self.context)
                self.savedDelayMilliseconds = savedDelay ?? delay
                self.notice = notice
                try await self.refreshLibrary()
            } catch {
                guard self.generation == revision else { return }
                self.report(error)
            }
            if self.generation == revision { self.isBusy = false }
        }
    }

    private struct Prepared {
        let token: UUID
        let missing: [String]
        let aspect: Double
        let initial: SubtitleRenderResult?
    }
    private func prepare(_ stored: SubtitleAsset, delay: Int64 = 0) async throws -> Prepared {
        let url = try await library.preparedURL(for: stored)
        let root = library.root
        let availableFonts = try await library.snapshot().fonts
        let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
        let missing = await Task.detached { SubtitleFonts.missing(stored.requiredFonts, imported: availableFonts) }.value
        let prepared = try await renderer.prepare(data: data, fontsDirectory: root.appending(path: "Fonts"))
        do {
            let initial = clock.isContent && viewport.width > 0 && viewport.height > 0
                ? try await renderer.render(token: prepared, width: viewport.width, height: viewport.height,
                    milliseconds: clock.time(at: ProcessInfo.processInfo.systemUptime) - delay) : nil
            return Prepared(token: prepared, missing: missing, aspect: stored.aspectRatio, initial: initial)
        } catch { await renderer.discard(prepared); throw error }
    }
    private func commit(_ stored: SubtitleAsset, ready: Prepared, delay: Int64, selectedContext: SubtitleContext?) {
        renderTask?.cancel()
        let old = token
        token = ready.token; asset = stored; delayMilliseconds = delay; savedDelayMilliseconds = delay
        self.selectedContext = selectedContext
        missingFonts = ready.missing; aspectRatio = ready.aspect
        if let initial = ready.initial, initial.changed { bitmap = initial.bitmap }
        else if !clock.isContent { bitmap = nil }
        error = nil
        if let old { Task { await renderer.discard(old) } }
        requestRender()
    }

    func adjustDelay(by delta: Int64) {
        guard asset != nil, !isBusy else { return }
        delayMilliseconds = min(3_600_000, max(-3_600_000, delayMilliseconds + delta))
        notice = nil
        showDelay()
        requestRender()
    }
    func setDelay(seconds: Double) {
        guard seconds.isFinite, abs(seconds) <= 3600, asset != nil, !isBusy else { return }
        delayMilliseconds = Int64((seconds*1000).rounded())
        notice = nil; showDelay(); requestRender()
    }
    func resetDelay() { setDelay(seconds: 0) }
    private func showDelay() {
        toastTask?.cancel(); showsDelayToast = true
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.showsDelayToast = false
        }
    }
    func rememberCalibration() {
        guard let asset, let context, !isBusy else { return }
        let delay = delayMilliseconds, revision = generation
        isBusy = true; error = nil
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.library.remember(assetID: asset.id, context: context, delay: delay)
                guard self.generation == revision else { return }
                self.savedDelayMilliseconds = delay
                self.notice = "校准已保存，下次播放自动恢复"
                try await self.refreshLibrary()
            } catch { self.report(error) }
            self.isBusy = false
        }
    }

    /// Write and validate first; only a fully prepared replacement can commit.
    /// Failures and cancellation preserve the previous track and its delay.
    func exportAndUse(to destination: URL) {
        guard let asset, !isBusy else { return }
        generation = UUID(); let revision = generation
        let delay = delayMilliseconds, boundContext = context
        isBusy = true; error = nil
        operation = Task { [weak self] in
            guard let self else { return }
            var stagedToken: UUID?
            do {
                let source = await self.library.url(for: asset)
                guard destination.standardizedFileURL != source.standardizedFileURL else { throw SubtitleDocument.Failure.encoding }
                let bytes = try await Task.detached(priority: .userInitiated) {
                    let document = try SubtitleDocument(url: source)
                    let shifted = try document.shifted(by: delay)
                    _ = try SubtitleDocument(data: shifted, extension: asset.format.rawValue)
                    return shifted
                }.value
                let stored = try await self.library.importSubtitle(data: bytes, name: destination.lastPathComponent, extension: asset.format.rawValue)
                let ready = try await self.prepare(stored)
                stagedToken = ready.token
                guard self.generation == revision, !Task.isCancelled else { await self.renderer.discard(ready.token); return }
                try await Task.detached { try bytes.write(to: destination, options: .atomic) }.value
                if let boundContext { try await self.library.remember(assetID: stored.id, context: boundContext, delay: 0) }
                guard self.generation == revision, !Task.isCancelled else { await self.renderer.discard(ready.token); return }
                self.commit(stored, ready: ready, delay: 0, selectedContext: boundContext)
                stagedToken = nil
                self.notice = "已另存并使用，时间差已写入文件"
                try await self.refreshLibrary()
            } catch {
                if let stagedToken { await self.renderer.discard(stagedToken) }
                if self.generation == revision { self.report(error) }
            }
            if self.generation == revision { self.isBusy = false }
        }
    }
    func importFonts(urls: [URL]) {
        guard !isBusy else { return }
        isBusy = true; error = nil
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                for url in urls {
                    let contents = try await Task.detached { (try Data(contentsOf: url), try SubtitleFonts.names(in: url)) }.value
                    _ = try await self.library.importFont(data: contents.0, extension: url.pathExtension, names: contents.1)
                }
                try await self.refreshLibrary()
                self.isBusy = false
                if let asset = self.asset {
                    let delay = self.delayMilliseconds
                    let saved = self.savedDelayMilliseconds
                    self.begin(delay: delay, savedDelay: saved, notice: "字体已导入，字幕已重新准备") { asset }
                } else { self.notice = "字体已导入" }
            } catch { self.report(error); self.isBusy = false }
        }
    }
    func clear() {
        let oldContext = context
        clearSelection()
        notice = "已清除当前字幕"
        if let oldContext { Task { [weak self] in
            guard let self else { return }
            do { try await self.library.forget(context: oldContext); try await self.refreshLibrary() }
            catch { self.report(error) }
        } }
    }
    private func clearSelection() {
        generation = UUID(); operation?.cancel(); isBusy = false
        renderTask?.cancel(); renderTask = nil
        if let token { Task { await renderer.discard(token) } }
        token = nil; asset = nil; bitmap = nil; delayMilliseconds = 0; savedDelayMilliseconds = 0
        missingFonts = []; selectedContext = nil; error = nil; notice = nil
    }
    private func refreshLibrary() async throws {
        let snapshot = try await library.snapshot()
        assets = snapshot.assets; bindings = snapshot.bindings; fonts = snapshot.fonts
        if asset == nil, !isBusy, let context,
           let binding = bindings.first(where: { $0.context == context }),
           let stored = assets.first(where: { $0.id == binding.assetID }) {
            use(stored, delay: binding.delayMilliseconds, restored: true)
        }
    }
    private func report(_ error: Error) {
        self.error = (error as? LocalizedError)?.errorDescription ?? "字幕操作失败，请检查文件和保存位置是否可访问。"
    }

    private func requestRender() {
        renderTask?.cancel(); renderTask = nil
        guard let token, clock.isContent, viewport.width > 0, viewport.height > 0 else { return }
        renderTask = Task { [weak self] in
            guard let self else { return }
            var next = Int64.min
            repeat {
                guard !Task.isCancelled, self.token == token, self.clock.isContent else { return }
                let time = self.clock.time(at: ProcessInfo.processInfo.systemUptime) - self.delayMilliseconds
                if time >= next {
                    do {
                        let frame = try await self.renderer.render(token: token, width: self.viewport.width, height: self.viewport.height, milliseconds: time, frameInterval: Int((1000/max(1,self.clock.framesPerSecond)).rounded()))
                        guard !Task.isCancelled, self.token == token else { return }
                        if frame.changed { self.bitmap = frame.bitmap }
                        next = frame.nextUpdateMilliseconds
                    } catch { if !Task.isCancelled { self.report(error) }; return }
                }
                guard self.clock.isPlaying else { return }
                let sleep: Int64 = next == Int64.max ? 300 : max(1, min(300, next - time))
                try? await Task.sleep(for: .milliseconds(sleep))
            } while !Task.isCancelled
        }
    }
}
