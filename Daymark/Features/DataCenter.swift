import SwiftUI
import UserNotifications
import UniformTypeIdentifiers
import AVFoundation
#if os(iOS)
import UIKit
#endif

struct BackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw JournalError.invalid }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct StorageOverview: View {
    @Environment(\.daymarkTheme) private var theme
    let events: [LifeEvent]
    var body: some View {
        let counts = Dictionary(grouping: events.filter { $0.routePoint == nil }, by: \.source).mapValues(\.count)
        let size = ByteCountFormatter.string(fromByteCount: Int64(events.reduce(0) { $0 + $1.bytes }), countStyle: .file)
        VStack(alignment: .leading, spacing: DS.inset) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(events.count)").font(.largeTitle.bold().monospacedDigit())
                Text("条记录").font(.subheadline)
                Spacer()
                Text("原始媒体 " + size).font(.footnote).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: DS.feedGap)], spacing: DS.feedGap) {
                ForEach(CaptureKind.allCases, id: \.self) { kind in
                    VStack(alignment: .leading, spacing: DS.feedGap) {
                        Label(kind.title, systemImage: kind.icon).font(.footnote).foregroundStyle(theme.accent)
                        Text(String(counts[kind, default: 0])).font(.title3.bold().monospacedDigit())
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .padding(DS.gap).background(DS.surface, in: RoundedRectangle(cornerRadius: DS.thumbnailRadius))
                        .accessibilityElement(children: .combine)
                }
            }
        }.padding(.vertical, DS.gap)
    }
}

struct DataCenter: View {
    @Environment(Library.self) private var library
    @State private var backup: BackupDocument?
    @State private var exporting = false
    @State private var secureBackup = false
    @State private var plainWarning = false
    @State private var importing = false
    @State private var deleting = false
    @State private var working = false
    @State private var message: String?
    var body: some View {
        Group {
            Group {
            #if os(macOS)
            desktopData
            #else
            List {
                if !library.drafts.isEmpty || library.draftError != nil {
                    Section {
                        if let error = library.draftError {
                            Text(error)
                            Button("重试") { library.refreshDrafts() }
                        }
                        ForEach(library.drafts) { draft in
                            DraftRow(draft: draft)
                        }
                    } header: { Text("未清理的录音草稿") } footer: {
                        Text("草稿独立于资料库，不随导出或删除记录处理。请单独恢复或删除。").font(DS.meta).foregroundStyle(.secondary)
                    }
                }
                LocalSyncSection()
                NavigationLink { HealthArchivePage() } label: {
                    LabeledContent("健康档案", value: library.healthError ? "读取失败" : "\(library.health.count) 条")
                }
                NavigationLink { DailyRoute() } label: {
                    LabeledContent("每日轨迹", value: "\(library.events.filter { $0.routePoint != nil }.count) 个位置")
                }
                StorageOverview(events: library.events).listRowSeparator(.hidden)
                NavigationLink { ProcessingList() } label: {
                    Label("任务与结果", systemImage: "checklist")
                }
                Section {
                    Button(library.empty ? "恢复加密备份" : "创建加密备份") { secureBackup = true }
                    Button("导出明文 JSON") { plainWarning = true }.disabled(library.empty)
                    Button("从明文 JSON 恢复") { importing = true }.disabled(!library.empty)
                } header: { Text("备份与迁移") } footer: {
                    Text("备份包含健康档案、运动路线、全部记录和原件，不含草稿。仅支持恢复到空库。明文文件不受密码保护。").font(DS.meta).foregroundStyle(.secondary)
                }
                Section {
                    Button("删除全部生命记录", role: .destructive) { deleting = true }
                        .disabled(library.empty)
                } footer: { Text("不影响旧清单、系统照片和已导出的副本。").font(DS.meta).foregroundStyle(.secondary) }
                if working { ProgressView() }
                if let message { Text(message) }
            }.listStyle(.plain).pageTitle("数据与同步")
            #endif
            }.disabled(working)
            .daymarkSheet(isPresented: $secureBackup) { SecureBackup(restoring: library.empty) }
            .confirmationDialog("明文包含健康档案、位置坐标、私人记录、照片元数据和录音。仍要导出？", isPresented: $plainWarning, titleVisibility: .visible) {
                Button("继续导出明文", role: .destructive) {
                    run {
                        backup = BackupDocument(data: try await library.journal.export())
                        exporting = true
                    }
                }
            }
            .confirmationDialog("永久删除本机全部生命记录、健康档案和媒体？此操作无法撤销。", isPresented: $deleting, titleVisibility: .visible) {
                Button("永久删除", role: .destructive) {
                    run {
                        #if os(iOS)
                        library.healthImport.configure(false, routes: false, library: library)
                        RouteRecorder.shared.setEnabled(false)
                        try RouteRecorder.shared.clearPending()
                        #endif
                        library.sync.includeHealth(false)
                        try await library.remove(Set(library.events.map(\.id)), clearHealth: true)
                        message = "本机生命记录已删除。"
                    }
                }
            }
            .fileExporter(isPresented: $exporting, document: backup, contentType: .json, defaultFilename: "Daymark") { result in
                backup = nil
                switch result {
                case .success: message = "导出完成。"
                case .failure(let error): message = error.localizedDescription
                }
            }
            .onChange(of: library.events) { _, _ in backup = nil }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                run {
                    let url = try result.get()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let data = try await Task.detached { try Data(contentsOf: url) }.value
                    try await library.journal.restore(data)
                    await library.refresh()
                    library.day = library.events.first?.occurredAt ?? Date()
                    message = "恢复成功，记录 \(library.events.count) 条，健康样本 \(library.health.count) 条。"
                }
            }
        }
    }
    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        working = true
        message = nil
        Task {
            defer { working = false }
            do { try await work() } catch { message = error.localizedDescription }
        }
    }
}

private struct ThemeChooser: View {
    @AppStorage(DaymarkTheme.preferenceKey) private var selected = DaymarkTheme.purple
    var body: some View {
        let current = selected
        VStack(alignment: .leading, spacing: DS.gap) {
            HStack {
                Label("主色调", systemImage: "paintpalette")
                Spacer()
                Text(current.title).font(.subheadline).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: DS.control), spacing: 0)], spacing: 4) {
                ForEach(DaymarkTheme.allCases) { choice in
                    Button { selected = choice } label: {
                        Circle().fill(choice.swatch)
                            .frame(width: 20, height: 20)
                            .overlay {
                                if current == choice {
                                    Image(systemName: "checkmark").font(.caption2.bold()).foregroundStyle(choice.ink)
                                    Circle().stroke(choice.accent, lineWidth: 1.5).padding(-3)
                                }
                            }
                            .frame(width: DS.control, height: DS.control).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(choice.title)
                    .accessibilityAddTraits(current == choice ? .isSelected : [])
                }
            }.id(current)
        }.padding(.vertical, DS.feedGap)
    }
}

struct Preferences: View {
    var startInterview: (() -> Void)? = nil
    var editorBusy = false
    @Environment(\.daymarkTheme) private var theme
    @Environment(Library.self) private var library
    @Environment(Privacy.self) private var privacy
    @Environment(\.scenePhase) private var phase
    @State private var permission = "未请求"
    var body: some View {
        NavigationStack {
            Group {
            #if os(macOS)
            desktopSettings
            #else
            List {
                ThemeChooser()
                NavigationLink { InterviewPage(startInterview: startInterview, editorBusy: editorBusy) } label: {
                    Label("自我独白", systemImage: "person.wave.2")
                }
                NavigationLink { DataCenter() } label: {
                    Label("数据与同步", systemImage: "externaldrive").badge(library.drafts.count)
                }
                Section {
                    Picker("照片解析", selection: Binding(get: { library.service.photoMode },
                        set: { mode in Task { await library.service.setPhotoMode(mode) } })) {
                        ForEach(PhotoMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                    }
                    Label(PhotoAnalyzer.status, systemImage: "cpu").font(.footnote)
                } header: { Text("本机图像分析") } footer: {
                    Text("默认在保存照片后提取画面文字、标签和相似特征。系统模型不可用时使用 Vision 和本机规则。仅处理保存到 Daymark 的照片，外部服务需另行确认。")
                        .font(DS.meta).foregroundStyle(.secondary)
                }
                Section {
                    NavigationLink { APISettings() } label: { Label("AI 摘要接口", systemImage: "sparkles") }
                    Picker("转录语言", selection: Binding(get: { library.service.language },
                            set: { library.service.language = $0 })) {
                        Text("普通话").tag("zh-CN")
                        Text("粤语").tag("zh-HK")
                        Text("英语").tag("en-US")
                    }.tint(theme.accent).id(theme)
                    Toggle("新录音自动在本机转录", isOn: Binding(get: { library.service.autoSpeech },
                        set: { value in Task { await library.service.setAutomatic(value, audio: true) } }))
                    Toggle("自动整理文字和非照片说明", isOn: Binding(get: { library.service.automatic },
                        set: { value in Task { await library.service.setAutomatic(value, audio: false) } }))
                } header: { Text("智能整理") } footer: {
                    Text("自动处理仅在本机运行。支持的离线语言取决于设备。外部 AI 仅手动调用。照片详情双击 AI 可直接发送。").font(DS.meta).foregroundStyle(.secondary)
                }
                NavigationLink { HealthPage() } label: {
                    Label("每日健康", systemImage: "heart.text.square")
                }
                Section("每日轨迹") { RouteControls() }
                Section("采集权限") {
                    LabeledContent { Text(permission) } label: { Label("麦克风", systemImage: "mic") }
                    LabeledContent { Text("仅限手动选择") } label: { Label("照片", systemImage: "photo") }
                    Button("打开系统设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }
                Section {
                    Button(privacy.enabled ? "关闭应用锁" : "开启应用锁") {
                        Task { await privacy.verify(changeSetting: true) }
                    }.disabled(privacy.verifying)
                    if let error = privacy.error { Text(error).font(.caption) }
                } footer: {
                    Text("开启后，启动或从后台返回时需通过面容 ID、触控 ID 或设备密码验证。").font(DS.meta).foregroundStyle(.secondary)
                }
                Section("隐私") {
                    Label("记录仅保存在本机", systemImage: "iphone")
                    Label("外部 AI 仅手动发送", systemImage: "lock.shield")
                    Text("卸载应用可能丢失记录。请定期在「数据」中手动导出，并妥善保管文件。")
                        .foregroundStyle(.secondary)
                }
                Section("关于") { LabeledContent("Daymark", value: (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") + " · 开发版") }
            }.sectionPage("设置")
            #endif
            }
            .onChange(of: phase, initial: true) { _, _ in
                switch AVAudioApplication.shared.recordPermission {
                case .granted: permission = "已允许"
                case .denied: permission = "已拒绝"
                default: permission = "未请求"
                }
            }
        }
    }
}


private struct DraftRow: View {
    let draft: AudioDraft
    @Environment(Library.self) private var library
    @State private var deleting = false
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: DS.gap) {
            Text(draft.started.formatted()).font(.headline)
            if library.events.contains(where: { $0.id == draft.id }) {
                Text("此会话已入库，请核对后删除草稿。")
            } else {
                Button("恢复可播放的片段") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            let chunks = try draft.playable()
                            guard !chunks.isEmpty else { throw JournalError.missing }
                            let total = try draft.files().count
                            let label = "恢复录音 · " + String(chunks.count) + "/" + String(total) + " 段"
                            try await library.journal.addRecording(id: draft.id, date: draft.occurredAt, text: draft.monologue == true ? Monologue.caption(label) : label, chunks: chunks)
                            await library.refresh()
                            library.day = draft.occurredAt
                            if chunks.count == total { try draft.discard() }
                            library.refreshDrafts()
                        } catch { self.error = error.localizedDescription }
                    }
                }
            }
            Button("删除草稿", role: .destructive) { deleting = true }
            if let error { Text(error).font(.caption) }
        }.buttonStyle(.borderless).disabled(busy)
        .confirmationDialog("永久删除这份录音草稿？", isPresented: $deleting, titleVisibility: .visible) {
            Button("永久删除", role: .destructive) {
                do { try draft.discard(); library.refreshDrafts() }
                catch { self.error = error.localizedDescription }
            }
        }
    }
}

private struct SecureBackup: View {
    let restoring: Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirmation = ""
    @State private var document: BackupDocument?
    @State private var importing = false
    @State private var exporting = false
    @State private var busy = false
    @State private var complete = false
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            Form {
                if complete {
                    Label(restoring ? "资料库已恢复" : "加密备份已保存", systemImage: "checkmark.circle")
                } else {
                    Section {
                        SecureField("备份密码", text: $password)
                        if !restoring { SecureField("再次输入密码", text: $confirmation) }
                    } footer: {
                        Text("至少 12 个字符。密码不保存在应用内，忘记后无法恢复。此密码独立于设备密码。")
                    }
                    Button(restoring ? "选择加密 JSON 并恢复" : "加密并选择保存位置") {
                        if restoring { importing = true }
                        else if password != confirmation { issue = "两次密码不一致。" }
                        else { create() }
                    }.disabled(password.count < 12 || busy)
                    if busy { ProgressView("正在处理，请稍候") }
                    if let issue { Text(issue).foregroundStyle(.red) }
                }
            }.disabled(busy)
            .pageTitle(restoring ? "恢复加密备份" : "创建加密备份")
            .toolbar { Button(complete ? "完成" : "取消") { dismiss() }.disabled(busy) }
            .interactiveDismissDisabled(busy)
            .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                          defaultFilename: "Daymark-encrypted") { result in
                document = nil
                switch result {
                case .success: complete = true
                case .failure(let error): issue = error.localizedDescription
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                busy = true
                issue = nil
                let secret = password
                password = ""
                Task {
                    defer { busy = false }
                    do {
                        let url = try result.get()
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        let plaintext = try await Task.detached {
                            try BackupCipher.open(Data(contentsOf: url), password: secret)
                        }.value
                        try await library.journal.restore(plaintext)
                        await library.refresh()
                        library.day = library.events.first?.occurredAt ?? Date()
                        complete = true
                    } catch { issue = error.localizedDescription }
                }
            }
        }
    }
    private func create() {
        busy = true
        issue = nil
        let secret = password
        password = ""
        confirmation = ""
        Task {
            defer { busy = false }
            do {
                let data = try await library.journal.export()
                let sealed = try await Task.detached { try BackupCipher.seal(data, password: secret) }.value
                document = BackupDocument(data: sealed)
                exporting = true
            } catch { issue = error.localizedDescription }
        }
    }
}

private struct InterviewPage: View {
    let startInterview: (() -> Void)?
    let editorBusy: Bool
    @Environment(Library.self) private var library
    @State private var presenting = false
    @AppStorage("monologue.months") private var months = 0
    @State private var scheduling = false
    @State private var reminderInfo = ""
    private var history: [LifeEvent] {
        library.events.filter(Monologue.matches).sorted { $0.occurredAt > $1.occurredAt }
    }

    var body: some View {
        List {
            Section {
                Text("给未来的自己").font(.title2.bold())
                Text("留一段今天的声音。可以犹豫、停顿，也可以和从前的自己意见不同。")
                    .foregroundStyle(.secondary)
                Button {
                    if let startInterview { startInterview() } else { presenting = true }
                } label: {
                    Label("进入独白", systemImage: "mic")
                }.buttonStyle(.borderedProminent).disabled(editorBusy)
                if editorBusy { Text("请先完成正在编辑的记录。") }
                DisclosureGroup("预览十个问题") {
                    ForEach(Monologue.questions, id: \.self) { question in Text(question) }
                }
            } footer: {
                Text("点击「开始录音」后才会打开麦克风。整段原声保存到时间线，沿用录音的转录和同步设置。")
            }
            Section {
                Picker("提醒我", selection: Binding(get: { months }, set: { value in
                    scheduling = true
                    Task { await schedule(value) }
                })) {
                    Text("关闭").tag(0)
                    Text("每半年").tag(6)
                    Text("每年").tag(12)
                }.pickerStyle(.segmented).disabled(scheduling)
                if !reminderInfo.isEmpty { Text(reminderInfo).font(.footnote) }
            } header: { Text("本机提醒") } footer: {
                Text("从开启当天起，按固定日期在晚上 8 点提醒。通知不显示问题或回答。")
            }
            Section("往期独白") {
                if history.isEmpty { Text("保存后，可以在这里回听每一次独白。").foregroundStyle(.secondary) }
                ForEach(history) { event in
                    NavigationLink { EventDetail(event: event) } label: {
                        Label(event.occurredAt.formatted(date: .long, time: .shortened), systemImage: "waveform")
                    }
                }
            }
        }
        .navigationTitle("自我独白")
        .task { await updateReminderInfo() }
        #if os(iOS)
        .sheet(isPresented: $presenting) {
            Composer(kind: .audio, selectedDay: Date(), monologue: true)
        }
        #endif
    }

    private var identifiers: [String] { ["monologue.year", "monologue.half"] }

    private func updateReminderInfo() async {
        guard months != 0 else { reminderInfo = ""; return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus != .denied else {
            reminderInfo = "通知被关闭，请在系统设置中允许 Daymark 发送通知。"
            return
        }
        let requests = await center.pendingNotificationRequests()
        let dates = requests.filter { identifiers.contains($0.identifier) }
            .compactMap { ($0.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() }
        if let next = dates.min() {
            reminderInfo = "下次提醒 · " + next.formatted(date: .long, time: .shortened)
        } else {
            reminderInfo = "没有待发送的提醒，请关闭后重新开启。"
        }
    }

    private func schedule(_ interval: Int) async {
        defer { scheduling = false }
        let center = UNUserNotificationCenter.current()
        if interval == 0 {
            center.removePendingNotificationRequests(withIdentifiers: identifiers)
            center.removeDeliveredNotifications(withIdentifiers: identifiers)
            months = 0
            reminderInfo = ""
            return
        }
        do {
            guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                reminderInfo = "未获通知权限，请在系统设置中允许通知。"
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "Daymark"
            content.body = "留一点时间，和自己聊聊。"
            content.sound = .default
            let now = Date()
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            for (index, offset) in (interval == 6 ? [12, 6] : [12]).enumerated() {
                guard let date = Monologue.nextReminder(from: now, months: offset, calendar: calendar) else {
                    throw JournalError.invalid
                }
                var parts = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
                parts.calendar = Calendar(identifier: .gregorian)
                let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: true)
                try await center.add(UNNotificationRequest(identifier: identifiers[index], content: content, trigger: trigger))
            }
            if interval == 12 { center.removePendingNotificationRequests(withIdentifiers: [identifiers[1]]) }
            months = interval
            await updateReminderInfo()
        } catch {
            center.removePendingNotificationRequests(withIdentifiers: identifiers)
            months = 0
            reminderInfo = "提醒设置失败，已关闭。请稍后重试。"
        }
    }
}

#if os(macOS)
private extension DataCenter {
    var desktopData: some View {
        ManagementPage {
            MacStorage(events: library.events)
            if !library.drafts.isEmpty || library.draftError != nil {
                ManagementGroup(title: "录音草稿 · 不随资料库备份或删除") {
                    if let error = library.draftError {
                        ManagementRow(title: error, icon: "exclamationmark.triangle") {
                            Button("重试") { library.refreshDrafts() }
                        }
                    }
                    ForEach(library.drafts) { draft in DraftRow(draft: draft).padding(.vertical, 10) }
                }
            }
            ManagementGroup(title: "") {
                ManagementLink(title: "健康档案", icon: "heart.text.square",
                               detail: library.healthError ? "读取失败" : "\(library.health.count) 条样本") { HealthArchivePage() }
                Divider().padding(.leading, 44)
                ManagementLink(title: "每日轨迹", icon: "map",
                               detail: "\(library.events.filter { $0.routePoint != nil }.count) 个位置") { DailyRoute() }
                Divider().padding(.leading, 44)
                ManagementLink(title: "任务与结果", icon: "checklist") { ProcessingList() }
            }
            LocalSyncSection()
            ManagementGroup(title: "备份与迁移") {
                ManagementRow(title: "加密备份", icon: "lock.doc", note: "含记录、原件、健康和轨迹，不含草稿。仅可恢复到空库。") {
                    Button(library.empty ? "恢复加密备份…" : "创建加密备份…") { secureBackup = true }
                        .buttonStyle(.borderedProminent)
                }
                Divider().padding(.leading, 44)
                ManagementRow(title: "明文 JSON", icon: "doc.text", note: "文件含私人资料，没有密码保护。") {
                    Button("导出…") { plainWarning = true }.disabled(library.empty)
                    Button("恢复…") { importing = true }.disabled(!library.empty)
                }
            }
            if working { ProgressView() }
            if let message { Text(message).foregroundStyle(.secondary).textSelection(.enabled) }
            ManagementGroup(title: "") {
                ManagementRow(title: "清空本机资料库", icon: "trash", note: "保留旧清单、系统照片、草稿和其他设备上的副本。", color: .red) {
                    Button("删除全部记录…", role: .destructive) { deleting = true }
                        .foregroundStyle(.red).disabled(library.empty)
                }
            }
        }
    }
}

private extension Preferences {
    var desktopSettings: some View {
        ManagementPage {
            ManagementGroup(title: "外观与记录") {
                MacPalette()
                Divider().padding(.leading, 44)
                ManagementLink(title: "自我独白", icon: "person.wave.2", detail: "问题与提醒") {
                    InterviewPage(startInterview: startInterview, editorBusy: editorBusy)
                }
            }
            ManagementGroup(title: "智能整理") {
                ManagementRow(title: "照片解析", icon: "photo.on.rectangle", note: PhotoAnalyzer.status) {
                    Picker("照片解析", selection: Binding(get: { library.service.photoMode },
                        set: { mode in Task { await library.service.setPhotoMode(mode) } })) {
                        ForEach(PhotoMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                    }.labelsHidden().frame(width: 186)
                }
                Divider().padding(.leading, 44)
                ManagementRow(title: "转录语言", icon: "globe") {
                    Picker("转录语言", selection: Binding(get: { library.service.language },
                        set: { library.service.language = $0 })) {
                        Text("普通话").tag("zh-CN")
                        Text("粤语").tag("zh-HK")
                        Text("英语").tag("en-US")
                    }.labelsHidden().frame(width: 124)
                }
                Divider().padding(.leading, 44)
                ManagementRow(title: "自动转录新录音", icon: "waveform", note: "在本机转录，可用语言取决于设备。") {
                    Toggle("自动转录新录音", isOn: Binding(get: { library.service.autoSpeech },
                        set: { value in Task { await library.service.setAutomatic(value, audio: true) } })).labelsHidden()
                }
                Divider().padding(.leading, 44)
                ManagementRow(title: "自动整理文字和非照片说明", icon: "text.alignleft") {
                    Toggle("自动整理文字和非照片说明", isOn: Binding(get: { library.service.automatic },
                        set: { value in Task { await library.service.setAutomatic(value, audio: false) } })).labelsHidden()
                }
                Divider().padding(.leading, 44)
                ManagementLink(title: "AI 摘要接口", icon: "sparkles", note: "仅手动发送。双击照片详情里的 AI 按钮会直接发送。") { APISettings() }
            }
            ManagementGroup(title: "隐私与安全") {
                ManagementRow(title: "采集权限", icon: "mic", note: "麦克风\(permission) · 照片仅限手动选择") {
                    Button("系统设置…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                Divider().padding(.leading, 44)
                ManagementRow(title: "应用锁", icon: privacy.enabled ? "lock.fill" : "lock.open",
                              note: "启动或切回 Daymark 时，用触控 ID 或 Mac 登录密码解锁。") {
                    Button(privacy.enabled ? "关闭应用锁…" : "开启应用锁…") {
                        Task { await privacy.verify(changeSetting: true) }
                    }.disabled(privacy.verifying)
                }
                if let error = privacy.error { Text(error).foregroundStyle(.red).padding(.bottom, 12) }
            }
            HStack {
                Text("资料保存在本机。卸载前请在「数据」中创建备份。")
                Spacer()
                Text("Daymark " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") + " · 开发版")
            }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
    }
}
#endif
