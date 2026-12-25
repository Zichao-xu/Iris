import IrisCore
import SwiftUI

struct VersionPicker: View {
    let client: WebDAVClient
    let folder: String
    let version: VideoVersion
    let change: (VideoVersion) async throws -> Void
    @State private var versions: [VideoVersion] = []
    @State private var target: VideoVersion?
    @State private var failed = false
    @State private var unavailable = false
    @State private var request = 0
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if unavailable {
                Button("无法读取其他版本，点此重试") { request += 1 }.foregroundStyle(.blue)
            } else if !versions.isEmpty {
                Text("切换清晰度").font(.headline)
                ForEach(versions) { option in
                    Button {
                        failed = false
                        target = option
                    } label: {
                        HStack {
                            Text(option.id).lineLimit(2).truncationMode(.middle)
                            Spacer()
                            if target == option { ProgressView() }
                            else { Image(systemName: "chevron.right") }
                        }.padding(10).background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }.disabled(target != nil)
                }
                if target != nil { Button("取消切换") { target = nil }.foregroundStyle(.blue) }
                if failed { Text("无法打开或画面规格、时长不匹配，已保留原片。").font(.footnote) }
                Divider()
            }
        }
        .task(id: request) {
            do {
                versions = version.alternatives(in: try await client.list(folder))
                unavailable = false
            } catch { if !Task.isCancelled { unavailable = true } }
        }
        .task(id: target) {
            guard let selected = target else { return }
            do { try await change(selected) }
            catch { if !Task.isCancelled { self.target = nil; failed = true } }
        }
        .onChange(of: phase) { if phase != .active { target = nil } }
    }
}
