import IrisCore
import SwiftUI

enum SourceLocation: Hashable {
    case servers, add, folder(WebDAVServer, String)

    var title: String {
        switch self {
        case .servers: "我的 NAS"
        case .add: "添加 NAS"
        case .folder(_, let path):
            path.split(separator: "/").last.map(String.init) ?? "片源"
        }
    }

    var parent: Self? {
        switch self {
        case .servers: nil
        case .add: .servers
        case .folder(let server, let path):
            path.isEmpty ? .servers : .folder(server, String(path.prefix(upTo: path.lastIndex(of: "/") ?? path.startIndex)))
        }
    }
}

/// Navigation, connection and playback use separate WebDAV sessions so that
/// closing this drawer never cancels a stream.
struct SourcePanel: View {
    let store: ServerStore
    @Binding var location: SourceLocation
    let close: (() -> Void)?
    let play: (WebDAVServer, String, String?) -> Void
    @State private var removing: WebDAVServer?
    @State private var contentHeight: CGFloat = .infinity
    @State private var reload = 0
    @State private var discPath: String?

    private var heading: String {
        if case .folder(_, let path) = location, !path.isEmpty, path == discPath { return "光盘文件" }
        return location.title
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if let parent = location.parent {
                    Button("上一级", systemImage: "chevron.backward") { location = parent }
                }
                Text(heading).font(.headline).lineLimit(1).truncationMode(.middle)
                    .padding(.leading, location == .servers ? 16 : 2)
                Spacer(minLength: 2)
                if case .folder = location {
                    Button("刷新", systemImage: "arrow.clockwise") { reload += 1 }
                } else if location == .servers && !store.servers.isEmpty {
                    Button("添加 NAS", systemImage: "plus") { location = .add }
                }
                if let close { Button("收起片源", systemImage: "xmark", action: close) }
            }
            .labelStyle(.iconOnly).buttonStyle(PanelButton()).frame(minHeight: 44).padding(.vertical, 4)
            Divider().padding(.horizontal, 12)
            ScrollView {
                VStack(spacing: 2) {
                    switch location {
                    case .servers: servers
                    case .add:
                        AddServerView { server in location = .folder(server, "") }
                    case .folder(let server, let path):
                        FolderContents(server: server, path: path, reload: $reload, discPath: $discPath,
                                       open: { location = .folder(server, path + "/" + $0) },
                                       play: { play(server, $0, $1) })
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(8)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .id(location)
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: contentHeight)
        }
        .environment(store)
        .foregroundStyle(.white)
        .tint(.white)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.12)).allowsHitTesting(false) }
        .alert("移除 NAS？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { server in
            Button("移除", role: .destructive) { store.remove(server) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("仅移除本机保存的连接和密码，NAS 上的文件会保留。") }
    }

    @ViewBuilder private var servers: some View {
        if store.servers.isEmpty {
            Button { location = .add } label: { SourceRow("添加 NAS", icon: "plus", detail: "WebDAV") }
        }
        ForEach(store.servers, id: \.self) { server in
            HStack(spacing: 0) {
                Button { location = .folder(server, "") } label: {
                    SourceRow(server.url.host() ?? "NAS", icon: "externaldrive",
                              detail: [server.user, server.url.port.map(String.init), server.url.path()]
                                .compactMap { $0 }.filter { !$0.isEmpty && $0 != "/" }.joined(separator: " · "))
                }
                Menu {
                    Button("移除 NAS", systemImage: "trash", role: .destructive) { removing = server }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("管理 NAS")
            }
        }
    }
}

private struct PanelButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(width: 44, height: 44).contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.45 : 1)
    }
}

private struct SourceRow: View {
    let title: String
    let icon: String
    let detail: String
    init(_ title: String, icon: String, detail: String = "") {
        self.title = title
        self.icon = icon
        self.detail = detail
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.title3).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.medium)).lineLimit(2).truncationMode(.middle)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if icon == "folder" { Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(.leading).padding(.horizontal, 8).padding(.vertical, 7)
        .frame(minHeight: 48).contentShape(Rectangle())
    }
}

private struct FolderContents: View {
    @Environment(ServerStore.self) private var store
    let server: WebDAVServer
    let path: String
    @Binding var reload: Int
    @Binding var discPath: String?
    let open: (String) -> Void
    let play: (String, String?) -> Void
    @State private var title: String?
    @State private var entries: [SourceEntry]?
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 2) {
            if let problem {
                Text(problem).font(.subheadline).multilineTextAlignment(.center).padding()
                Button("重试") { reload += 1 }.buttonStyle(.bordered)
            } else if let entries {
                if let discPath {
                    HStack(spacing: 0) {
                        Button { play(discPath, nil) } label: {
                            SourceRow(title ?? "播放蓝光原盘", icon: "play.circle.fill", detail: title == nil ? "" : "播放蓝光原盘")
                        }
                        if discPath != path {
                            Button("浏览光盘文件", systemImage: "folder") { open(String(discPath.dropFirst())) }
                                .labelStyle(.iconOnly).buttonStyle(PanelButton())
                        }
                    }
                } else if entries.isEmpty {
                    Text("此目录没有蓝光原盘或可播放的视频").font(.subheadline).foregroundStyle(.secondary).padding()
                }
                ForEach(entries) { entry in
                    Button {
                        if entry.isDirectory { open(entry.name) } else { play(path, entry.name) }
                    } label: {
                        SourceRow(entry.name, icon: entry.isDirectory ? "folder" : "film",
                                  detail: entry.isDirectory ? "" : entry.size.formatted(.byteCount(style: .file)))
                    }
                }
            } else {
                ProgressView("正在读取目录").padding()
            }
        }
        .task(id: reload) { await load() }
    }

    private func load() async {
        problem = nil
        entries = nil
        discPath = nil
        title = nil
        let client = store.client(for: server)
        defer { client.invalidate() }
        do {
            let found = try await client.list(path)
            guard !Task.isCancelled else { return }
            if path.isEmpty, let mount = await WebDAVDiscSource.mountedDisc(in: found, client: client) {
                guard !Task.isCancelled else { return }
                discPath = mount
                entries = []
            } else {
                if found.contains(where: { $0.isDirectory && $0.name.uppercased() == "BDMV" }) { discPath = path }
                entries = found.filter { ($0.isDirectory || $0.isVideo) && !$0.name.hasPrefix(".") }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
            if let discPath, !Task.isCancelled {
                let source = WebDAVDiscSource(client: client, path: discPath)
                defer { source.cancel() }
                let resolved = await source.discTitle()
                if !Task.isCancelled { title = resolved }
            }
        } catch { if !Task.isCancelled { problem = message(error) } }
    }
}

private struct AddServerView: View {
    @Environment(ServerStore.self) private var store
    let connected: (WebDAVServer) -> Void
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var problem: String?
    @State private var connecting = false

    private var url: URL? {
        let text = address.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let url = URL(string: text.contains("://") ? text : "http://" + text), let host = url.host(), !host.isEmpty,
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    var body: some View {
        VStack(spacing: 8) {
            TextField("WebDAV 地址和端口", text: $address)
                .keyboardType(.URL).textContentType(.URL)
            TextField("用户名", text: $user).textContentType(.username)
            SecureField("密码", text: $password).textContentType(.password)
            if let problem {
                Text(problem).font(.footnote).foregroundStyle(.red)
            }
            Button { connecting = true } label: {
                if connecting { ProgressView().frame(maxWidth: .infinity) }
                else { Text("连接").frame(maxWidth: .infinity) }
            }
            .buttonStyle(.borderedProminent).tint(.blue)
            .disabled(url == nil || connecting)
        }
        .textFieldStyle(.roundedBorder)
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .padding(6)
        .disabled(connecting)
        .task(id: connecting) {
            guard connecting, let url else { return }
            problem = nil
            let server = WebDAVServer(url: url, user: user)
            let secret = password
            let client = WebDAVClient(server: server, password: secret)
            defer { client.invalidate(); connecting = false }
            do {
                _ = try await client.list("")
                guard !Task.isCancelled else { return }
                store.add(server, password: secret)
                connected(server)
            } catch { if !Task.isCancelled { problem = message(error) } }
        }
    }
}

func message(_ error: Error) -> String {
    if let error = error as? WebDAVError { return error.localizedDescription }
    return switch (error as? URLError)?.code {
    case .timedOut, .cannotConnectToHost, .cannotFindHost: "连不上这个地址，请检查地址、端口，以及手机是否在同一个网络"
    case .notConnectedToInternet: "没有网络，或者没有允许 Iris 访问本地网络"
    case .serverCertificateUntrusted, .secureConnectionFailed: "这台服务器的证书不受信任"
    default: "连接失败，请稍后再试"
    }
}
