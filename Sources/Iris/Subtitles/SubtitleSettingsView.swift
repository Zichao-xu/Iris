import SwiftUI

struct SubtitleSettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var subtitles: SubtitleSession
    @State private var showsLibrary = false
    @State private var showsFonts = false
    @State private var delayInput = "0"
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(subtitles.asset?.name ?? "无外挂字幕")
                    .lineLimit(2).truncationMode(.middle)
                    .help(subtitles.asset?.name ?? "选择字幕或从字幕库恢复")
                Spacer()
                if subtitles.hasSubtitle { Button("清除") { subtitles.clear() } }
                Button("选择…", action: model.chooseSubtitle)
            }
            HStack {
                Button("字幕库（\(subtitles.assets.count)）") { showsLibrary = true }
                    .popover(isPresented: $showsLibrary) {
                        SubtitleLibraryView(subtitles: subtitles, disc: model.selectedDisc) { showsLibrary = false }
                    }
                Spacer()
                if subtitles.isBusy { ProgressView().controlSize(.small); Text("正在准备…").font(.caption) }
            }
            if subtitles.hasSubtitle {
                HStack {
                    Text("时间校准").foregroundStyle(.secondary)
                    Spacer()
                    Text(subtitles.delayDescription).monospacedDigit()
                }
                HStack(spacing: 6) {
                    Button("−5 秒") { subtitles.adjustDelay(by: -5000) }
                    Button("−0.5") { subtitles.adjustDelay(by: -500) }
                    TextField("秒", text: $delayInput)
                        .frame(width: 68).multilineTextAlignment(.center)
                        .onSubmit { if let value = Double(delayInput) { subtitles.setDelay(seconds: value) } }
                        .help("输入秒数后回车；正数延后，负数提前")
                    Button("+0.5") { subtitles.adjustDelay(by: 500) }
                    Button("+5 秒") { subtitles.adjustDelay(by: 5000) }
                    Button("归零") { subtitles.resetDelay() }
                }.controlSize(.small)
                Text("调整立即生效；G / H 微调，⇧G / ⇧H 每次 5 秒。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(subtitles.hasUnsavedCalibration ? "保存校准" : "记住此字幕") { subtitles.rememberCalibration() }
                        .disabled(!subtitles.canRemember)
                    Button("另存并使用…", action: model.exportSubtitle)
                }
                if subtitles.context == nil {
                    Text("确认正片与光盘版本后，才能保存自动匹配。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text(subtitles.asset?.embeddedFonts == true ? "包含内嵌字体" : subtitles.missingFonts.isEmpty ? "字体已就绪" : "缺少 \(subtitles.missingFonts.count) 种字体")
                        .font(.caption).foregroundStyle(subtitles.missingFonts.isEmpty ? Color.secondary : .orange)
                    Button("详情") { showsFonts = true }
                        .popover(isPresented: $showsFonts) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(subtitles.fontDescription).textSelection(.enabled)
                                    Text("保留字幕指定字体；缺失时临时替代。导入字体仅供此软件使用。")
                                        .font(.caption).foregroundStyle(.secondary)
                                }.padding(14)
                            }.frame(width: 340, height: 180)
                        }
                    Spacer()
                    Button("导入字体…", action: model.chooseFonts)
                }
            }
            if let notice = subtitles.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
            if let error = subtitles.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(subtitles.isBusy)
        .onChange(of: subtitles.delayMilliseconds) { _, value in delayInput = String(format: "%.2f",Double(value)/1000) }
        .onAppear { delayInput = String(format: "%.2f",Double(subtitles.delayMilliseconds)/1000) }
    }
}

private struct SubtitleLibraryView: View {
    @ObservedObject var subtitles: SubtitleSession
    let disc: DiscVolume?
    let dismiss: () -> Void
    @State private var search = ""
    private var filtered: [SubtitleAsset] {
        subtitles.assets.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }
    private func suggests(_ asset: SubtitleAsset) -> Bool {
        guard let disc else { return false }
        let words = disc.info.displayName.lowercased().components(separatedBy: .alphanumerics.inverted).filter { $0.count >= 4 }
        return words.contains { asset.name.lowercased().contains($0) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("本地字幕库").font(.headline)
            TextField("搜索字幕名称", text: $search)
            Text("名称相似仅作候选；确认并保存后，下次才会自动匹配。")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if filtered.isEmpty { Text(subtitles.assets.isEmpty ? "选择一次字幕后，原文件会保存在这里。" : "没有匹配的字幕。").foregroundStyle(.secondary) }
                    ForEach(filtered) { asset in
                        Button {
                            subtitles.use(asset); dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(asset.name).lineLimit(2).multilineTextAlignment(.leading)
                                Text("\(asset.format.rawValue.uppercased()) · \(asset.eventCount) 条" + (suggests(asset) ? " · 名称相似" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                        Divider()
                    }
                }
            }.frame(height: 240)
            Text("\(filtered.count) / \(subtitles.assets.count) 份字幕").font(.caption).foregroundStyle(.secondary)
        }.padding(16).frame(width: 360)
    }
}

struct SubtitleMergeRequest: Identifiable {
    let id = UUID()
    let urls: [URL]
    let offsets: [Int64]
}
struct SubtitleMergeView: View {
    let request: SubtitleMergeRequest
    @ObservedObject var subtitles: SubtitleSession
    @Environment(\.dismiss) private var dismiss
    @State private var inputs: [String]
    init(request: SubtitleMergeRequest, subtitles: SubtitleSession) {
        self.request = request; self.subtitles = subtitles
        _inputs = State(initialValue: request.offsets.map { String(format: "%.3f",Double($0)/1000) })
    }
    private var offsets: [Int64]? {
        let numbers = inputs.compactMap(Double.init)
        guard numbers.count == inputs.count, numbers.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 360000 }), numbers.first == 0,
              zip(numbers,numbers.dropFirst()).allSatisfy({ $0 <= $1 }) else { return nil }
        return numbers.map { Int64(($0*1000).rounded()) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("确认字幕拼接位置").font(.headline)
            Text("开始位置按光盘章节建议，请核对每集实际开始时间。不会自动猜测后直接应用；样式或附件冲突时保留原字幕。")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                ForEach(request.urls.indices, id: \.self) { index in
                    HStack {
                        Text(request.urls[index].lastPathComponent).lineLimit(2)
                        Spacer()
                        TextField("开始秒数", text: $inputs[index]).frame(width: 90)
                            .disabled(index == 0)
                        Text("秒")
                    }.padding(.vertical, 4)
                }
            }.frame(maxHeight: 220)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("合并并使用") {
                    if let offsets { subtitles.importMerged(urls: request.urls, offsets: offsets); dismiss() }
                }.disabled(offsets == nil).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 540)
    }
}
