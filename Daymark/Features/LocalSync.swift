import SwiftUI
import Network
import CryptoKit
import Security

private enum SyncIdentity {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.daymark.lan.v1",
         kSecAttrAccount as String: "local-group"]
    }

    static func store(_ code: String) throws {
        guard let key = Data(base64Encoded: code), key.count == 32 else { throw JournalError.invalid }
        let values: [String: Any] = [kSecValueData as String: Data(code.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var result = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(query.merging(values) { _, v in v } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw APIError.credential }
    }

    static func load() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound {
            #if os(macOS)
            return try rotate()
            #else
            return nil
            #endif
        }
        guard status == errSecSuccess, let value = result as? Data,
              let key = Data(base64Encoded: value), key.count == 32 else { throw APIError.credential }
        return key
    }

    static func rotate() throws -> Data {
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try store(key.base64EncodedString())
        return key
    }
}

@MainActor @Observable final class LocalSync {
    private(set) var message = "等待启动"
    private(set) var last: Date?
    private(set) var enabled = !UserDefaults.standard.bool(forKey: "sync.paused")
    private(set) var healthEnabled = UserDefaults.standard.bool(forKey: "sync.health.v1")
    func includeHealth(_ value: Bool) {
        if value {
            guard let key = try? SyncIdentity.load() else {
                message = "请先配对 Mac 后再启用健康同步"
                return
            }
            UserDefaults.standard.set(Data(SHA256.hash(data: key)), forKey: "sync.health.group")
        } else { UserDefaults.standard.removeObject(forKey: "sync.health.group") }
        healthEnabled = value
        UserDefaults.standard.set(value, forKey: "sync.health.v1")
        restart()
    }
    private var active = false
    private var monitor: NWPathMonitor?
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var link: NWConnection?
    private var session: Task<Void,Never>?
    private var retry: Task<Void,Never>?
    private weak var library: Library?
    private var generation = 0
    private var cache: URL { URL.cachesDirectory.appendingPathComponent("Daymark-incoming-v1") }

    func setActive(_ value: Bool, library: Library) {
        self.library = library
        active = value
        restart()
    }

    func toggle(_ value: Bool) {
        enabled = value
        UserDefaults.standard.set(!value, forKey: "sync.paused")
        restart()
    }

    func join(_ code: String) throws {
        includeHealth(false)
        try SyncIdentity.store(code.trimmingCharacters(in: .whitespacesAndNewlines))
        toggle(true)
    }

    func renew() throws {
        includeHealth(false)
        _ = try SyncIdentity.rotate()
        restart()
    }

    func restart() {
        generation += 1
        monitor?.cancel()
        monitor = nil
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        session?.cancel()
        retry?.cancel()
        link?.cancel()
        link = nil
        guard enabled, active else {
            message = "已暂停"
            if !enabled { try? FileManager.default.removeItem(at: cache) }
            return
        }
        let token = generation
        do {
            #if os(iOS)
            let seed = URL.cachesDirectory.appendingPathComponent("Daymark-link")
            if FileManager.default.fileExists(atPath: seed.path) {
                let text = try String(contentsOf: seed, encoding: .utf8)
                try SyncIdentity.store(text.trimmingCharacters(in: .whitespacesAndNewlines))
                try FileManager.default.removeItem(at: seed)
            }
            #endif
            guard let key = try SyncIdentity.load() else { message = "等待本机授权"; return }
            if healthEnabled && UserDefaults.standard.data(forKey: "sync.health.group") != Data(SHA256.hash(data: key)) {
                includeHealth(false)
                return
            }
            message = "正在发现设备"
            #if os(macOS)
            let service = try NWListener(using: SyncTransport.parameters(key))
            listener = service
            service.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    guard let self, self.generation == token, self.link == nil else { connection.cancel(); return }
                    self.connect(connection, server: true)
                }
            }
            service.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    switch state {
                    case .ready:
                        guard let port = self.listener?.port else { return }
                        self.listener?.service = .init(name: "Daymark", type: SyncTransport.type,
                            txtRecord: SyncTransport.advertisement(key: key, port: port))
                        self.message = "等待移动设备"
                    case .failed, .waiting: self.retryLater("请检查本地网络权限")
                    default: break
                    }
                }
            }
            let paths = NWPathMonitor()
            monitor = paths
            paths.pathUpdateHandler = { [weak self] path in
                Task { @MainActor in
                    guard let self, self.generation == token, path.status == .satisfied,
                          let port = self.listener?.port, port.rawValue > 0 else { return }
                    self.listener?.service = .init(name: "Daymark", type: SyncTransport.type,
                        txtRecord: SyncTransport.advertisement(key: key, port: port))
                }
            }
            paths.start(queue: .main)
            service.start(queue: .main)
            #else
            let search = NWBrowser(for: .bonjourWithTXTRecord(type: SyncTransport.type, domain: "local."), using: .tcp)
            browser = search
            search.browseResultsChangedHandler = { [weak self] results, _ in
                Task { @MainActor in
                    guard let self, self.generation == token, self.link == nil,
                          let result = results.randomElement(),
                          let options = try? SyncTransport.parameters(key) else { return }
                    options.preferNoProxies = true
                    self.connect(NWConnection(to: SyncTransport.endpoint(result, key: key), using: options), server: false)
                }
            }
            search.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    switch state {
                    case .failed, .waiting: self.retryLater("请检查本地网络权限")
                    default: break
                    }
                }
            }
            search.start(queue: .main)
            #endif
        } catch { message = "无法读取同步密钥，请检查钥匙串" }
    }

    private func retryLater(_ status: String) {
        message = status
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled { self?.restart() }
        }
    }

    private func connect(_ connection: NWConnection, server: Bool) {
        guard let library else { connection.cancel(); return }
        link = connection
        retry?.cancel()
        let token = generation
        message = "正在验证设备"
        let wire = SyncTransport(connection: connection, journal: library.journal, cache: cache, healthEnabled: healthEnabled)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            Task { @MainActor in
                guard let self, let connection, self.link === connection else { return }
                switch state {
                case .ready: self.message = "正在同步"
                case .failed, .waiting: connection.cancel()
                default: break
                }
            }
        }
        connection.start(queue: .global(qos: .utility))
        let previous = session
        session = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            let timeout = Task {
                try? await Task.sleep(for: .seconds(90))
                if !Task.isCancelled { connection.cancel() }
            }
            defer { timeout.cancel(); connection.cancel() }
            let status: String
            do {
                let conflicts = try await wire.exchange(server: server)
                guard !Task.isCancelled else { return }
                self.last = Date()
                status = conflicts == 0 ? "已同步" : "有 \(conflicts) 条修改不一致，已保留各端版本"
            } catch { status = "同步未完成，稍后重试" }
            await library.refresh()
            guard token == self.generation else { return }
            if server {
                self.link = nil
                self.message = status
            } else { self.retryLater(status) }
        }
    }
}

struct LocalSyncSection: View {
    @Environment(Library.self) private var library
    @State private var code = ""
    @State private var problem = false
    @State private var rotate = false
    var body: some View {
        let sync = library.sync
        Group {
        #if os(macOS)
        ManagementGroup(title: "设备同步") {
            ManagementRow(title: "局域网自动同步", icon: "arrow.triangle.2.circlepath",
                          note: sync.message + (sync.last.map { " · 上次完成 " + $0.formatted() } ?? "")) {
                if sync.enabled { Button("重新连接") { sync.restart() } }
                Toggle("局域网自动同步", isOn: Binding(get: { sync.enabled }, set: sync.toggle)).labelsHidden()
            }
            if sync.enabled {
                Divider().padding(.leading, 44)
                ManagementRow(title: "设备密钥", icon: "key",
                              note: "同一密钥的设备可同步记录、原件和分析。请勿分享密钥。") {
                    if code.isEmpty {
                        Button("显示设备密钥") {
                            do { code = try SyncIdentity.load()?.base64EncodedString() ?? "" }
                            catch { problem = true }
                        }
                    } else {
                        Button("隐藏密钥") { code = "" }
                    }
                }
                if !code.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(code).font(.body.monospaced()).textSelection(.enabled)
                        Button("更换密钥并断开旧设备…", role: .destructive) { rotate = true }
                            .confirmationDialog("所有移动设备将需要重新授权", isPresented: $rotate) {
                                Button("更换密钥", role: .destructive) {
                                    do { try sync.renew(); code = "" } catch { problem = true }
                                }
                            }
                    }.padding(.leading, 44).padding(.bottom, 14)
                }
                if problem { Text("请检查密钥或钥匙串权限。").foregroundStyle(.red).padding(.bottom, 12) }
            }
        }
        #else
        Section {
            Toggle("局域网自动同步", isOn: Binding(get: { sync.enabled }, set: sync.toggle))
            if sync.enabled {
                HStack {
                    Text(sync.message)
                    Spacer()
                    Button("重新连接") { sync.restart() }
                }
                if let date = sync.last { Text("上次完成 " + date.formatted()).foregroundStyle(.secondary) }
                SecureField("备用方式 · 粘贴 Mac 设备密钥", text: $code)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if !code.isEmpty {
                    Button("连接 Mac") {
                        do { try sync.join(code); code = ""; problem = false }
                        catch { problem = true }
                    }
                }
                if problem { Text("请检查密钥或钥匙串权限。").foregroundStyle(.red) }
            }
        } header: { Text("设备同步") } footer: {
            Text("只与持有相同密钥的设备交换全部已保存记录、原件和分析。请勿分享密钥。删除仅限本机，另一端副本需单独删除。")
        }
        #endif
        }
        .onDisappear { code = "" }
        .onChange(of: sync.enabled) { _, _ in code = "" }
    }
}
