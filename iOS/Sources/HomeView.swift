import IrisCore
import IrisMPV
import SwiftUI

struct HomeView: View {
    @Environment(ServerStore.self) private var store
    @State private var adding = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.servers, id: \.self) { server in
                    NavigationLink { FolderView(client: store.client(for: server), path: "", name: server.url.host() ?? "NAS") } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.url.host() ?? server.url.absoluteString)
                                Text(server.user).font(.footnote).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "externaldrive") }
                    }
                }
                .onDelete { $0.map { store.servers[$0] }.forEach(store.remove) }
            }
            .overlay {
                if store.servers.isEmpty {
                    ContentUnavailableView {
                        Label("还没有 NAS", systemImage: "externaldrive")
                    } description: {
                        Text("Iris 通过 WebDAV 播放 NAS 上的蓝光原盘。")
                    } actions: {
                        Button("添加 NAS") { adding = true }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Iris")
            .toolbar {
                if !store.servers.isEmpty { Button("添加 NAS", systemImage: "plus") { adding = true } }
            }
            .sheet(isPresented: $adding) { AddServerView() }
        }
    }
}

private struct AddServerView: View {
    @Environment(ServerStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var problem: String?
    @State private var connecting = false

    private var url: URL? {
        let text = address.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let url = URL(string: text.contains("://") ? text : "http://" + text), url.host() != nil else { return nil }
        return url
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("地址", text: $address, prompt: Text("192.168.1.10:5005"))
                        .keyboardType(.URL).textContentType(.URL)
                    TextField("用户名", text: $user).textContentType(.username)
                    SecureField("密码", text: $password).textContentType(.password)
                } footer: {
                    if let problem { Text(problem).foregroundStyle(.red) } else { Text("在 NAS 上打开 WebDAV 服务后，填它的地址和端口。密码只存在这台设备的钥匙串里。") }
                }
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle("添加 NAS").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if connecting { ProgressView() } else { Button("连接", action: connect).disabled(url == nil) }
                }
            }
        }
    }

    private func connect() {
        guard let url else { return }
        connecting = true
        problem = nil
        let server = WebDAVServer(url: url, user: user)
        Task {
            defer { connecting = false }
            do {
                _ = try await WebDAVClient(server: server, password: password).list("")
                store.add(server, password: password)
                dismiss()
            } catch { problem = message(error) }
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

struct FolderView: View {
    let client: WebDAVClient
    let path: String
    let name: String
    @State private var entries: [SourceEntry]?
    @State private var isDisc = false
    @State private var problem: String?
    @State private var playing: Playing?

    private struct Playing: Identifiable {
        let name: String, player: DiscPlayer
        var id: ObjectIdentifier { ObjectIdentifier(player) }
    }

    var body: some View {
        List {
            if isDisc {
                Button { playing = Playing(name: name, player: DiscPlayer(source: source, engine: engine)) } label: { Label("播放蓝光原盘", systemImage: "opticaldisc").frame(minHeight: 44) }
            }
            ForEach(entries ?? []) { entry in
                if entry.isDirectory {
                    NavigationLink { FolderView(client: client, path: path + "/" + entry.name, name: entry.name) } label: { Label(entry.name, systemImage: "folder") }
                } else {
                    Button { playing = Playing(name: entry.name, player: DiscPlayer(source: source, file: entry.name, engine: engine)) } label: {
                        Label { LabeledContent(entry.name, value: entry.size.formatted(.byteCount(style: .file))) } icon: { Image(systemName: "film") }
                    }
                    .foregroundStyle(.primary)
                }
            }
        }
        .overlay {
            if let problem {
                ContentUnavailableView {
                    Label("打不开", systemImage: "exclamationmark.triangle")
                } description: { Text(problem) } actions: { Button("重试") { Task { await load() } } }
            } else if entries == nil {
                ProgressView()
            } else if entries?.isEmpty == true {
                ContentUnavailableView("这里没有能播的内容", systemImage: "folder", description: Text("可以播放含有 BDMV 的蓝光文件夹，或者 m2ts 视频文件。"))
            }
        }
        .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
        .task { if entries == nil { await load() } }
        .refreshable { await load() }
        .fullScreenCover(item: $playing) { PlayerView(name: $0.name, player: $0.player) }
    }

    private var engine: MPVEngine { MPVEngine(screen: UIScreen.main.nativeBounds.size) }
    private var source: WebDAVDiscSource { WebDAVDiscSource(client: client, path: path) }

    private func load() async {
        problem = nil
        do {
            let found = try await client.list(path).filter { ($0.isDirectory || $0.isVideo) && !$0.name.hasPrefix(".") }
            isDisc = found.contains { $0.name.uppercased() == "BDMV" }
            entries = found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch is CancellationError {} catch { problem = message(error) }
    }
}
