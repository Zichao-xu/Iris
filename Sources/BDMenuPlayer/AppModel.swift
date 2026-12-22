import AppKit
import Foundation
import Combine
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var discs: [DiscVolume] = []
    @Published var selectedDiscID: DiscVolume.ID? {
        didSet {
            guard selectedDiscID != oldValue else { return }
            selectionChanged()
            autoPlayIfReady()
        }
    }
    @Published private(set) var isScanning = false
    let playback = PlaybackController()
    let subtitles = SubtitleSession()
    @Published var pendingMerge: SubtitleMergeRequest?
    private var timelineObservation: AnyCancellable?
    private var captionObservation: AnyCancellable?
    private var scanTask: Task<Void, Never>?
    private var volumeObservers: [NSObjectProtocol] = []
    /// Discs that already started on their own, so Stop is not undone by a rescan.
    private var autoPlayedDiscIDs: Set<DiscVolume.ID> = []

    var selectedDisc: DiscVolume? {
        guard let selectedDiscID else { return discs.first }
        return discs.first { $0.id == selectedDiscID }
    }

    init() {
        timelineObservation = playback.$timeline.sink { [weak self] clock in
            guard let self else { return }
            self.subtitles.updateClock(clock, disc: self.selectedDisc)
        }
        captionObservation = subtitles.$asset.combineLatest(playback.$timeline).sink { [weak self] asset, clock in
            self?.playback.setDiscCaptionsHidden(asset != nil && clock.isContent)
        }
        refreshDiscs()
        observeVolumes()
    }

    /// Rescans automatically when a disc is inserted or ejected. A freshly
    /// mounted BD-ROM can take a moment before its BDMV tree is readable.
    private func observeVolumes() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            volumeObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshDiscs(after: .seconds(1)) }
            })
        }
    }

    func refreshDiscs(after delay: Duration = .zero) {
        scanTask?.cancel()
        isScanning = true
        scanTask = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            // Picks up a MakeMKV installed while the app is running.
            BackendLocator.prepareMakeMKVIntegration()
            let scanned = await Task.detached(priority: .userInitiated) {
                DiscScanner.scan()
            }.value
            guard let self, !Task.isCancelled else { return }
            self.discs = scanned
            if let active = self.playback.activeDiscID, !scanned.contains(where: { $0.id == active }) {
                self.playback.stop()
                self.playback.dismissFailure()
            }
            if self.selectedDiscID == nil || !scanned.contains(where: { $0.id == self.selectedDiscID }) {
                self.selectedDiscID = scanned.first?.id
            }
            self.isScanning = false
            self.autoPlayIfReady()
        }
    }

    func chooseSubtitle() {
        guard selectedDisc != nil, !subtitles.isBusy else { return }
        let panel = NSOpenPanel()
        panel.title = "选择外挂字幕"
        panel.prompt = "使用字幕"
        panel.allowedContentTypes = ["srt", "ass", "ssa"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        if urls.count == 1, let url = urls.first { subtitles.importSubtitle(url: url) }
        else if let disc = selectedDisc {
            pendingMerge = SubtitleMergeRequest(urls: urls,
                offsets: SubtitleComposer.suggestedOffsets(fileCount: urls.count, disc: disc.info))
        }
    }

    func exportSubtitle() {
        guard let asset = subtitles.asset, !subtitles.isBusy else { return }
        let panel = NSSavePanel()
        panel.title = "另存校准字幕并使用"
        panel.prompt = "另存并使用"
        panel.allowedContentTypes = [UTType(filenameExtension: asset.format.rawValue)].compactMap { $0 }
        let name = (asset.name as NSString).deletingPathExtension
        let seconds = abs(Double(subtitles.delayMilliseconds))/1000
        let suffix = subtitles.delayMilliseconds == 0 ? "校准" : String(format: "%@%.2f秒", subtitles.delayMilliseconds > 0 ? "延后" : "提前", seconds)
        panel.nameFieldStringValue = "\(name)_\(suffix).\(asset.format.rawValue)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        subtitles.exportAndUse(to: url)
    }

    func chooseFonts() {
        guard !subtitles.isBusy else { return }
        let panel = NSOpenPanel()
        panel.title = "导入字幕配套字体"
        panel.prompt = "导入字体"
        panel.allowedContentTypes = ["ttf", "otf", "ttc"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        subtitles.importFonts(urls: panel.urls)
    }

    /// Re-reads the discs after the user installs or activates a backend.
    func recheckBackend() {
        playback.dismissFailure()
        refreshDiscs()
    }

    /// Like a hardware player: an inserted disc starts its menu by itself,
    /// unless it is known not to open.
    private func autoPlayIfReady() {
        guard
            let disc = selectedDisc,
            !disc.info.needsDecryptionBackend,
            !playback.isSessionActive,
            playback.failure == nil,
            !autoPlayedDiscIDs.contains(disc.id)
        else { return }
        autoPlayedDiscIDs.insert(disc.id)
        playSelectedDisc()
    }

    /// Stops a session that belongs to a disc other than the selected one.
    private func selectionChanged() {
        guard let active = playback.activeDiscID, active != selectedDiscID else { return }
        playback.stop()
        playback.dismissFailure()
    }

    func playSelectedDisc() {
        guard let selectedDisc else { return }
        playback.play(disc: selectedDisc)
    }
}
