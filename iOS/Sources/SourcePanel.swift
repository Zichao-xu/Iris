import IrisCore
import SwiftUI

enum SourceLocation: Hashable {
    case add, folder(WebDAVServer, String)

    var title: String {
        switch self {
        case .add: "添加 NAS"
        case .folder(_, let path):
            path.split(separator: "/").last.map(String.init) ?? "片源"
        }
    }

    var parent: Self? {
        switch self {
        case .add: nil
        case .folder(let server, let path):
            path.isEmpty ? .add : .folder(server, String(path.prefix(upTo: path.lastIndex(of: "/") ?? path.startIndex)))
        }
    }
}

/// Navigation, connection and playback use separate WebDAV sessions so that
/// closing this drawer never cancels a stream.
struct SourcePanel: View {
    let store: ServerStore
    @Binding var location: SourceLocation
    let close: (() -> Void)?
    let connected: (WebDAVServer, String?) -> Void
    let play: (WebDAVServer, String, String?) -> Void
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
                    .padding(.leading, location == .add ? 16 : 2)
                Spacer(minLength: 2)
                if case .folder = location {
                    Button("刷新", systemImage: "arrow.clockwise") { reload += 1 }
                }
                if let close { Button("收起片源", systemImage: "xmark", action: close) }
            }
            .labelStyle(.iconOnly).buttonStyle(PanelButton()).frame(minHeight: 44).clearCamera().padding(.vertical, 4)
            Divider().padding(.horizontal, 12)
            ScrollView {
                VStack(spacing: 2) {
                    switch location {
                    case .add:
                        AddServerView(connected: connected)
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
        PlayerRows(spacing: 2) {
            if let problem {
                Text(problem).font(.subheadline).multilineTextAlignment(.center).padding()
                Button("重试") { reload += 1 }.buttonStyle(.bordered)
            } else if let entries {
                if let discPath {
                    Button { play(discPath, nil) } label: {
                        SourceRow(title ?? "播放蓝光原盘", icon: "play.circle.fill", detail: title == nil ? "" : "播放蓝光原盘")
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
            if found.contains(where: { $0.isDirectory && $0.name.uppercased() == "BDMV" }) { discPath = path }
            entries = found.filter { ($0.isDirectory || $0.isVideo) && !$0.name.hasPrefix(".") }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if let discPath, !Task.isCancelled {
                let source = WebDAVDiscSource(client: client, path: discPath)
                defer { source.cancel() }
                let resolved = await source.discTitle()
                if !Task.isCancelled { title = resolved }
            }
        } catch { if !Task.isCancelled { problem = message(error) } }
    }
}

struct AddServerView: View {
    @Environment(ServerStore.self) private var store
    var home = false
    var startup = false
    @State private var automatic = false
    let connected: (WebDAVServer, String?) -> Void
    @State private var address = ""
    @State private var user = ""
    // A stored password never enters the keyboard’s text buffer.
    @State private var password = ""
    @State private var stored: (server: WebDAVServer, count: Int)?
    @Environment(\.scenePhase) private var scenePhase
    @State private var problem: String?
    @State private var connecting = false
    @State private var secure = false
    @State private var revealed = false
    @State private var previewEnd: Date?
    @State private var settings = false
    @State private var passwordHelp = false
    @State private var removing: WebDAVServer?
    @State private var initialized = false
    @State private var remember = true
    @State private var focus: Field?
    private enum Field { case address, user, password }
    // Capture edits synchronously. A delayed binding update can otherwise restore
    // the penultimate value when a burst of keyboard events ends in a focus change.
    private struct LoginField: UIViewRepresentable {
        let kind: Field
        @Binding var text: String
        @Binding var focus: Field?
        let submit: () -> Void

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
            CGSize(width: proposal.width ?? 0, height: max(44, uiView.intrinsicContentSize.height))
        }

        func makeUIView(context: Context) -> UITextField {
            let field = UITextField()
            field.font = .preferredFont(forTextStyle: .body)
            field.adjustsFontForContentSizeCategory = true
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.spellCheckingType = .no
            field.smartQuotesType = .no
            field.smartDashesType = .no
            field.keyboardType = kind == .address ? .URL : .default
            field.returnKeyType = kind == .password ? .go : .next
            field.placeholder = kind == .address ? "WebDAV 地址和端口" : (kind == .user ? "用户名" : nil)
            field.accessibilityLabel = field.placeholder ?? "密码"
            field.delegate = context.coordinator
            field.addTarget(context.coordinator, action: #selector(Coordinator.edited), for: .editingChanged)
            return field
        }

        func updateUIView(_ field: UITextField, context: Context) {
            context.coordinator.owner = self
            if field.text != text && (text.isEmpty || field.markedTextRange == nil) {
                field.text = text
            }
            field.isEnabled = context.environment.isEnabled
            if focus == kind && !field.isFirstResponder {
                DispatchQueue.main.async { [weak field, weak coordinator = context.coordinator] in
                    if coordinator?.owner.focus == kind { field?.becomeFirstResponder() }
                }
            } else if focus != kind && field.isFirstResponder {
                field.resignFirstResponder()
            }
        }

        @MainActor final class Coordinator: NSObject, UITextFieldDelegate {
            var owner: LoginField
            init(_ owner: LoginField) { self.owner = owner }
            @objc func edited(_ field: UITextField) { owner.text = field.text ?? "" }
            func textFieldDidBeginEditing(_ field: UITextField) { owner.focus = owner.kind }
            func textFieldDidEndEditing(_ field: UITextField) {
                if owner.focus == owner.kind { owner.focus = nil }
            }
            func textFieldShouldReturn(_ field: UITextField) -> Bool {
                switch owner.kind {
                case .address: owner.focus = .user
                case .user: owner.focus = .password
                case .password: owner.submit()
                }
                return false
            }
        }
    }

    private var server: WebDAVServer? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("://"),
              let url = URL(string: (secure ? "https://" : "http://") + text),
              let host = url.host(), !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, (1...65535).contains(url.port ?? 80)
        else { return nil }
        return WebDAVServer(url: url, user: user)
    }

    private var usingStored: Bool { stored != nil && stored?.server == server }
    private var passwordCount: Int { usingStored ? (stored?.count ?? 0) : password.count }
    private var canConnect: Bool { server != nil && (user.isEmpty || passwordCount > 0) }

    private func submit() {
        guard canConnect, !connecting else { return }
        focus = nil
        revealed = false
        connecting = true
    }

    var body: some View {
        if home {
            GeometryReader { space in
                ScrollView {
                    VStack(spacing: 0) {
                        HStack {
                            Spacer()
                            Button("连接设置", systemImage: "gearshape") { focus = nil; revealed = false; settings = true }
                                .labelStyle(.iconOnly).font(.title2).buttonStyle(PanelButton())
                        }
                        .padding(.top, 10).padding(.trailing, -12)
                        if focus == nil {
                            Color.clear.frame(height: min(64, space.size.height * 0.036))
                            if let path = Bundle.main.path(forResource: "Iris-Black", ofType: "png"),
                               let icon = UIImage(contentsOfFile: path) {
                                Image(uiImage: icon).resizable().frame(width: 72, height: 72)
                                    .clipShape(Circle()).accessibilityHidden(true)
                            }
                            Text("Iris").font(.system(size: 26, weight: .semibold, design: .rounded))
                                .padding(.top, 14).padding(.bottom, 32)
                        }
                        form
                        Spacer(minLength: 32)
                        HStack(spacing: 36) {
                            Button("新建连接") { select(nil); focus = .address }
                            Button("连接帮助") { focus = nil; revealed = false; settings = true }
                        }
                        .font(.callout).foregroundStyle(.secondary).frame(minHeight: 44)
                        .padding(.bottom, 12)
                    }
                    .frame(maxWidth: 430, minHeight: space.size.height)
                    .padding(.horizontal, 19).frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                .disabled(connecting)
            }
            .background(RadialGradient(colors: [Color(white: 0.145), Color(white: 0.035)],
                                       center: .top, startRadius: 0, endRadius: 590).ignoresSafeArea())
            .tint(.white)
            .opacity(automatic ? 0 : 1)
            .accessibilityHidden(automatic)
            .overlay {
                if automatic {
                    VStack(spacing: 18) {
                        ProgressView("正在连接…")
                        Button("返回登录页") { connecting = false; automatic = false }
                            .frame(minHeight: 44)
                    }.tint(.white)
                }
            }
            .alert("忘记密码？", isPresented: $passwordHelp) {
                Button("好") {}
            } message: { Text("请在 NAS 管理页面重设账号密码，或联系管理员。") }
            .fullScreenCover(isPresented: $settings) {
                NavigationStack {
                    Form {
                        Section {
                            ForEach([true, false], id: \.self) { https in
                                Button {
                                    secure = https
                                } label: {
                                    HStack {
                                        Text(https ? "HTTPS 安全访问" : "HTTP 普通访问").foregroundStyle(.primary)
                                        Spacer()
                                        if secure == https { Image(systemName: "checkmark").foregroundStyle(.blue) }
                                    }.contentShape(Rectangle())
                                }.accessibilityAddTraits(secure == https ? .isSelected : [])
                            }
                        } header: { Text("WebDAV 连接方式") } footer: {
                            Text("请与 NAS 上启用的协议和端口保持一致。HTTP 不加密传输，仅建议在可信的局域网中使用。")
                        }
                        Section("如何填写") {
                            Text("在 NAS 的 WebDAV 设置中查看端口。地址可填 IP 或域名，后面加冒号和端口，例如 nas.local:5005。也可以粘贴完整网址。")
                            Text("请使用有权读取影片目录的 NAS 账号。勾选后，连接成功会把密码保存在本机钥匙串。取消勾选并连接成功后，Iris 会移除已存密码，只在这次运行期间使用。")
                        }
                    }
                    .navigationTitle("连接设置").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarLeading) {
                        Button("返回", systemImage: "arrow.left") { settings = false }.labelStyle(.iconOnly)
                    } }
                }.tint(.white)
            }
        } else {
            form.padding(6)
        }
    }

    private func select(_ server: WebDAVServer?) {
        focus = nil
        clearPassword()
        if let server, let info = store.passwordInfo(for: server) {
            stored = (server, info.count)
            remember = info.remembered
        } else {
            remember = server == nil
        }
        secure = server?.url.scheme?.lowercased() == "https"
        address = server.map { String($0.url.absoluteString.dropFirst(secure ? 8 : 7)) } ?? ""
        user = server?.user ?? ""
    }

    private func clearPassword() {
        previewEnd = nil
        stored = nil
        password = ""
        revealed = false
        problem = nil
    }

    private var input: Binding<String> {
        Binding(get: { password }, set: { value in
            guard value != password else { return }
            if stored != nil || value.isEmpty { revealed = false }
            let appended = value.count == password.count + 1 && value.hasPrefix(password)
            previewEnd = appended && !revealed && focus == .password ? Date().addingTimeInterval(1) : nil
            stored = nil
            password = value
            problem = nil
        })
    }

    private var maskedLine: String {
        if previewEnd != nil, !usingStored, let last = password.last {
            return String(repeating: "•", count: password.count - 1) + String(last)
        }
        return String(repeating: "•", count: passwordCount)
    }

    private var passwordRow: some View {
        row {
            LoginField(kind: .password, text: input, focus: $focus, submit: submit)
                // A composing IME may override foreground color, so cover the entire text layer.
                .overlay {
                    if !revealed || usingStored { fieldColor.allowsHitTesting(false) }
                }
                .accessibilityLabel("密码")
                .accessibilityValue(usingStored ? "有可用密码" : (password.isEmpty ? "未输入" : "已输入"))
            .overlay {
                GeometryReader { bounds in
                    if passwordCount == 0 {
                        Text("密码").foregroundStyle(Color(uiColor: .placeholderText))
                            .frame(height: bounds.size.height).allowsHitTesting(false)
                    } else if !revealed {
                        Canvas { context, size in
                            let line = context.resolve(Text(verbatim: maskedLine).font(.body).foregroundColor(.white))
                            let width = line.measure(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: size.height)).width
                            context.draw(line, at: CGPoint(x: min(0, size.width - width), y: size.height / 2), anchor: .leading)
                        }
                    } else if usingStored, let server {
                        ScrollView(.horizontal) {
                            Text(verbatim: store.password(for: server) ?? "请重新输入密码")
                                .lineLimit(1).fixedSize().frame(height: bounds.size.height)
                        }
                        .scrollIndicators(.hidden)
                        .onTapGesture { focus = .password }
                    }
                }
                .allowsHitTesting(usingStored && revealed)
                .accessibilityHidden(true)
            }
            .privacySensitive()
            .task(id: previewEnd) {
                guard let end = previewEnd else { return }
                do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) }
                catch { return }
                if previewEnd == end { previewEnd = nil }
            }
            if focus == .password && passwordCount > 0 {
                Button("清空密码", systemImage: "xmark.circle.fill", action: clearPassword)
                    .labelStyle(.iconOnly).buttonStyle(PanelButton()).foregroundStyle(.secondary)
            }
            Button(revealed ? "隐藏密码" : "显示密码", systemImage: revealed ? "eye" : "eye.slash") {
                previewEnd = nil
                revealed.toggle()
            }.labelStyle(.iconOnly).buttonStyle(PanelButton()).foregroundStyle(.secondary)
                .disabled(passwordCount == 0)
        }
    }

    private var fieldColor: Color { Color(white: 0.16) }

    private func row<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 4, content: content)
            .padding(.leading, 16).padding(.trailing, 6).frame(minHeight: home ? 52 : 44)
            .fixedSize(horizontal: false, vertical: true)
            .background(fieldColor, in: RoundedRectangle(cornerRadius: 13))
    }

    private var form: some View {
        PlayerRows(spacing: home ? 10 : 8) {
            row {
                LoginField(kind: .address, text: $address, focus: $focus, submit: submit)
                    .onChange(of: address) { _, value in
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        for scheme in ["https://", "http://"] where trimmed.lowercased().hasPrefix(scheme) {
                            secure = scheme == "https://"
                            address = String(trimmed.dropFirst(scheme.count))
                        }
                    }
                Menu {
                    if store.servers.isEmpty { Text("暂无连接记录") }
                    ForEach(store.servers.reversed(), id: \.self) { server in
                        Button { select(server) } label: {
                            Text(server.url.absoluteString)
                            Text(server.user)
                        }
                    }
                    if let server, store.servers.contains(server) {
                        Divider()
                        Button("忘记此连接", systemImage: "trash", role: .destructive) { revealed = false; removing = server }
                    }
                } label: {
                    Image(systemName: "clock.arrow.circlepath").frame(width: 44, height: 44)
                        .foregroundStyle(.secondary).contentShape(Rectangle())
                }
                .accessibilityLabel("连接历史").accessibilityIdentifier("connectionHistory")
                .simultaneousGesture(TapGesture().onEnded { revealed = false })
            }
            .padding(.bottom, home ? 8 : 0)
            row {
                LoginField(kind: .user, text: $user, focus: $focus, submit: submit)
            }
            passwordRow
            HStack {
                Button {
                    remember.toggle()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: remember ? "checkmark.circle.fill" : "circle")
                            .font(.body).foregroundStyle(remember ? Color.blue : .secondary)
                        Text("记住密码")
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityValue(remember ? "已勾选" : "未勾选")
                .accessibilityAddTraits(remember ? .isSelected : [])
                Spacer()
                if home {
                    Button("忘记密码？") { focus = nil; revealed = false; passwordHelp = true }
                        .frame(minHeight: 44)
                }
            }
            .font(.footnote).foregroundStyle(.secondary)
            .padding(.top, home ? -10 : -8).padding(.bottom, home ? 8 : -8)
            Toggle("HTTPS 安全访问", isOn: $secure).tint(.blue).foregroundStyle(.secondary)
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
            if !address.isEmpty && server == nil && focus != .address {
                Text("请检查 WebDAV 地址和端口").font(.footnote).foregroundStyle(.red)
            }
            Button(action: submit) {
                Group {
                    if connecting { ProgressView().tint(.black) } else { Text("连接").font(.headline) }
                }
                .frame(maxWidth: .infinity, minHeight: home ? 48 : 44)
                .background(!canConnect ? Color.white.opacity(0.12) : .white, in: RoundedRectangle(cornerRadius: 13))
                .foregroundStyle(!canConnect ? Color.white.opacity(0.45) : .black)
            }.disabled(!canConnect)
        }
        .disabled(connecting)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            select(store.servers.last)
            if startup && usingStored && remember {
                automatic = true
                submit()
            }
        }
        .onChange(of: server) { _, new in
            if problem != nil { problem = nil }
            if (stored != nil && new != stored?.server) || !password.isEmpty {
                clearPassword()
            }
        }
        .onChange(of: focus) { _, field in if field != .password { revealed = false; previewEnd = nil } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { revealed = false; previewEnd = nil } }
        .onDisappear { revealed = false; previewEnd = nil }
        .alert("忘记此连接？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { server in
            Button("忘记", role: .destructive) {
                if store.remove(server) { select(store.servers.last) }
                else { problem = "无法移除已存密码，请解锁后重试" }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("仅移除本机保存的连接和密码，NAS 上的文件会保留。") }
        .task(id: connecting) {
            guard connecting else { return }
            defer { if !Task.isCancelled { connecting = false; automatic = false } }
            guard let server else { return }
            problem = nil
            guard let secret = usingStored ? store.password(for: server) : password else {
                clearPassword()
                problem = "未能读取密码，请重新输入"
                return
            }
            let client = WebDAVClient(server: server, password: secret)
            defer { client.invalidate() }
            do {
                let root = try await client.list("")
                guard !Task.isCancelled else { return }
                let disc = await WebDAVDiscSource.mountedDisc(in: root, client: client)
                guard !Task.isCancelled else { return }
                guard automatic || store.add(server, password: secret, remember: remember) else {
                    problem = "无法更新密码保存设置，请解锁设备后重试"
                    return
                }
                connected(server, disc)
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
