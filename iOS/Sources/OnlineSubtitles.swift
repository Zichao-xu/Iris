import SwiftUI
import IrisCore

struct OnlineSubtitles: View {
    let player: DiscPlayer
    let title: String
    let imported: () -> Void
    @State private var query = ""
    @State private var releases: [SubtitleSearch.Release] = []
    @State private var captions: [SubtitleSearch.Caption] = []
    @State private var selection: SubtitleSearch.Release?
    @State private var notice = ""
    @State private var work: Task<Void, Never>?
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let selection {
                Button("重新选择版本", systemImage: "chevron.left") {
                    cancel()
                    self.selection = nil
                    captions = []
                }.foregroundStyle(.blue)
                Text("Anime Tosho · " + selection.title).font(.caption).foregroundStyle(.secondary)
            } else {
                HStack {
                    TextField("输入片名", text: $query).focused($editing)
                        .submitLabel(.search).onSubmit(search).autocorrectionDisabled()
                        .padding(10).background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    Button("搜索", action: search).foregroundStyle(.blue).frame(minWidth: 44, minHeight: 44)
                        .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Text("点搜索后，仅将上方关键词发送给 Anime Tosho。唯一同名版本会自动展开。").font(.caption).foregroundStyle(.secondary)
            }
            if work != nil {
                HStack { ProgressView(); Text("正在加载…"); Spacer(); Button("取消", action: cancel) }
            }
            if !notice.isEmpty { Text(notice).font(.subheadline) }
            if selection == nil {
                ForEach(releases) { release in
                    Button { select(release) } label: { Text(release.title).resultRow() }
                }
            } else {
                if captions.isEmpty && work == nil, let selection {
                    Button("重新加载") { select(selection) }.foregroundStyle(.blue)
                }
                ForEach(captions) { caption in
                    Button {
                        run("下载或加载失败，原字幕已保留。点选字幕重试。") {
                            try await player.addSubtitle(online: caption)
                            imported()
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(caption.language + " · " + caption.format).foregroundStyle(.blue)
                            if !caption.label.isEmpty { Text(caption.label) }
                            Text(caption.episode).font(.caption).foregroundStyle(.secondary)
                        }.resultRow()
                    }.disabled(work != nil)
                }
            }
        }
        .onAppear { query = SubtitleSearch.suggestion(title) }
        .onDisappear { cancel() }
    }

    private func search() {
        // Commit any marked text from the active input method before reading the binding.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        releases = []
        run("搜索失败，请检查网络后重试。") {
            await Task.yield()
            try Task.checkCancellation()
            let term = query
            let list = try await SubtitleSearch.search(term)
            try Task.checkCancellation()
            releases = list
            if list.isEmpty { notice = "没有找到匹配版本，试试其他片名。" }
            if let match = SubtitleSearch.exactRelease(list, for: term) {
                selection = match
                try await loadCaptions(match)
            }
        }
    }

    private func select(_ release: SubtitleSearch.Release) {
        selection = release
        run("无法读取字幕列表，请重试。") { try await loadCaptions(release) }
    }

    private func loadCaptions(_ release: SubtitleSearch.Release) async throws {
        let list = try await SubtitleSearch.captions(release)
        try Task.checkCancellation()
        captions = list
        if list.isEmpty { notice = "此版本没有可用的文字字幕。" }
    }

    private func cancel() {
        work?.cancel()
        work = nil
        notice = ""
    }

    private func run(_ failure: String, operation: @escaping @MainActor () async throws -> Void) {
        cancel()
        editing = false
        work = Task { @MainActor in
            do { try await operation() }
            catch { if !Task.isCancelled { notice = failure } }
            if !Task.isCancelled { work = nil }
        }
    }
}

private extension View {
    func resultRow() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}
