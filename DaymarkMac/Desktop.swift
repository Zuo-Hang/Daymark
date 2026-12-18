import SwiftUI
import AppKit
import UniformTypeIdentifiers

@main
struct DaymarkDesktop: App {
    @AppStorage(DaymarkTheme.preferenceKey) private var theme = DaymarkTheme.purple
    @State private var library = Library()
    @State private var privacy = Privacy()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        Window("Daymark", id: "library") {
            Group {
                if library.ready {
                    DesktopLibrary()
                } else if let issue = library.issue {
                    ContentUnavailableView {
                        Label("无法打开资料库", systemImage: "lock.doc")
                    } description: { Text(issue) } actions: {
                        Button("重试") { Task { await library.load() } }
                    }
                } else { ProgressView("读取资料库").task { await library.load() } }
            }
            .frame(minWidth: 870, minHeight: 600)
            .onChange(of: library.ready && !privacy.locked, initial: true) { _, active in
                library.sync.setActive(active, library: library)
            }
            .environment(library).environment(privacy)
            .environment(\.daymarkTheme, theme).tint(theme.accent)
            .alert("处理提示", isPresented: Binding(get: { library.service.notice != nil },
                set: { if !$0 { library.service.notice = nil } })) {
                    Button("知道了") { library.service.notice = nil }
                } message: { Text(library.service.notice ?? "") }
            .modifier(PrivacyCover(privacy: privacy))
            .onDisappear { ProfileStore.endSession() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                ProfileStore.endSession()
                privacy.enterBackground()
            }
            .onChange(of: phase) { _, value in
                if value == .active { library.service.foreground() }
            }
        }
        .defaultSize(width: 1120, height: 760)
        .commands { SidebarCommands() }
    }
}

struct PrivacyCover: ViewModifier {
    let privacy: Privacy
    func body(content: Content) -> some View {
        content.disabled(privacy.locked).accessibilityHidden(privacy.locked)
            .overlay {
                if privacy.locked { LockScreen(privacy: privacy).background(Color.daymarkBackground).ignoresSafeArea() }
            }
    }
}

private enum Destination: String, CaseIterable {
    case route = "足迹", timeline = "时间线", memory = "记忆", photos = "影像", audio = "录音", files = "文件", tags = "照片标签", data = "数据", preferences = "设置"
    var symbol: String {
        switch self {
        case .timeline: "clock"
        case .route: "map"
        case .memory: "magnifyingglass"
        case .photos: "photo.on.rectangle"
        case .audio: "waveform"
        case .files: "doc"
        case .tags: "number"
        case .data: "externaldrive"
        case .preferences: "gearshape"
        }
    }
    func includes(_ event: LifeEvent) -> Bool {
        switch self {
        case .photos: event.isPhoto || event.source == .video
        case .audio: event.source == .audio
        case .files: event.source == .file
        default: false
        }
    }
}

private struct DesktopLibrary: View {
    @Environment(Library.self) private var library
    @Environment(\.daymarkTheme) private var theme
    @State private var page = Destination.timeline
    @State private var capture: CaptureKind?
    @State private var editing = false
    @State private var capturing = false
    @State private var interviewing = false
    @State private var restricted = false
    var body: some View {
        NavigationSplitView {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.inset) {
                    if let capture {
                        Button { editing = true } label: {
                            action(capturing ? "返回采集" : "继续录入", capture.icon)
                        }.buttonStyle(.plain)
                    } else {
                        Menu { captureItems } label: { action("新建记录", "plus") }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    }
                    Group {
                        links("浏览", [.timeline, .memory, .route])
                        links("资料库", [.photos, .audio, .files, .tags])
                        links("管理", [.data, .preferences])
                    }.disabled(capturing)
                }.padding(DS.gap)
            }
            .navigationTitle("Daymark")
            .navigationSplitViewColumnWidth(min: 165, ideal: 195, max: 250)
            .safeAreaInset(edge: .bottom) {
                Label("\(library.events.count) 条本机记录", systemImage: "internaldrive")
                    .font(.callout).foregroundStyle(.secondary).padding()
            }
        } detail: {
            ZStack {
                if !editing {
                    browser
                        .navigationTitle(page.rawValue)
                        .toolbar {
                            ToolbarItem(placement: .primaryAction) {
                                if capture != nil {
                                    Button("继续录入") { editing = true }
                                } else {
                                    Menu { captureItems } label: { Label("新建记录", systemImage: "plus") }
                                }
                            }
                        }
                }
                // Keep one live editor while browsing, including its unsaved attachment.
                if let capture {
                    Composer(kind: capture, selectedDay: page == .timeline && restricted ? library.day : Date(),
                             monologue: interviewing, closeEditor: {
                                 interviewing = false
                                 editing = false
                                 capturing = false
                                 self.capture = nil
                             }, captureChanged: { capturing = $0 })
                        .opacity(editing ? 1 : 0)
                        .disabled(!editing)
                        .allowsHitTesting(editing)
                        .accessibilityHidden(!editing)
                }
            }
            .navigationTitle(editing ? "新建记录" : page.rawValue)
        }
        .modifier(PhotoDropTarget(selectedDay: page == .timeline && restricted ? library.day : nil))
    }

    private func action(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.headline)
            .frame(maxWidth: .infinity).padding(.vertical, DS.gap)
            .foregroundStyle(theme.ink)
            .background(theme.swatch, in: RoundedRectangle(cornerRadius: DS.radius))
    }

    private func begin(_ kind: CaptureKind) {
        if capture == nil { capture = kind }
        editing = true
    }

    @ViewBuilder private var browser: some View {
        switch page {
        case .timeline:
            Timeline(capture: Binding(get: { capture }, set: { if let kind = $0 { begin(kind) } }), restricted: $restricted)
        case .route: NavigationStack { DailyRoute() }
        case .memory: Memories()
        case .photos, .audio, .files: MediaBrowser(page: page).id(page)
        case .tags: NavigationStack { TagOverview() }
        case .data: NavigationStack { DataCenter() }
        case .preferences:
            Preferences(startInterview: {
                guard capture == nil else { return }
                interviewing = true
                begin(.audio)
            }, editorBusy: capture != nil)
        }
    }

    @ViewBuilder private var captureItems: some View {
        Button("文字", systemImage: "square.and.pencil") { begin(.text) }.keyboardShortcut("n")
        Button("影像", systemImage: "photo") { begin(.photo) }.keyboardShortcut("i", modifiers: [.command,.shift])
        Button("录音", systemImage: "mic") { begin(.audio) }.keyboardShortcut("r", modifiers: [.command,.shift])
        Button("文件", systemImage: "doc") { begin(.file) }
    }

    private func links(_ title: String, _ items: [Destination]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.bold()).foregroundStyle(.secondary).padding(.leading, DS.gap)
            ForEach(items, id: \.self) { item in
                Button { editing = false; page = item } label: {
                    HStack(spacing: DS.gap) {
                        Image(systemName: item.symbol).frame(width: 18).foregroundStyle(theme.accent)
                        Text(item.rawValue).fontWeight(!editing && page == item ? .semibold : .regular)
                        Spacer()
                        if item == .data && !library.drafts.isEmpty {
                            Text(String(library.drafts.count)).font(.caption)
                        }
                    }
                    .padding(.horizontal, DS.gap).frame(height: 35)
                    .background(!editing && page == item ? theme.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(!editing && page == item ? .isSelected : [])
            }
        }
    }
}

private struct MediaBrowser: View {
    let page: Destination
    @Environment(Library.self) private var library
    @State private var selected: UUID?
    @State private var query = ""
    var body: some View {
        let items = library.events.filter { page.includes($0) && (query.isEmpty || $0.searchableText.localizedStandardContains(query)) }
        HSplitView {
            VStack {
                TextField("搜索" + page.rawValue, text: $query).textFieldStyle(.roundedBorder).padding(.horizontal)
                List(items, selection: $selected) { event in
                    HStack {
                        if event.isPhoto {
                            FeedPhoto(event: event, square: true).frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 8))
                        } else { EventBadge(event: event) }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(event.text.isEmpty ? event.attachmentName ?? event.displayTitle : event.text).lineLimit(1)
                            Text(event.occurredAt.formatted()).font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 4).tag(event.id)
                }.listStyle(.inset)
            }.frame(minWidth: 205, idealWidth: 260, maxWidth: 340, maxHeight: .infinity, alignment: .top)
            NavigationStack {
                if let event = items.first(where: { $0.id == selected }) {
                    EventDetail(event: event).id(event.id)
                } else {
                    ContentUnavailableView(items.isEmpty ? "暂无匹配记录" : "选择一条记录", systemImage: page.symbol)
                }
            }.frame(minWidth: 400, maxHeight: .infinity)
        }
    }
}

struct DesktopSheet<Content: View>: View {
    @Environment(Privacy.self) private var privacy
    let content: Content
    var body: some View {
        content.formStyle(.grouped)
            .frame(minWidth: 510, idealWidth: 560, minHeight: 440, idealHeight: 580)
            .modifier(PrivacyCover(privacy: privacy))
    }
}

/// The menu bar always offers a stop action while the recording window is behind another app.
@MainActor final class RecordingStatus: NSObject {
    static let shared = RecordingStatus()
    private var item: NSStatusItem?
    private weak var owner: VoiceCapture?

    func update(_ voice: VoiceCapture) {
        guard voice.state == .recording || voice.state == .paused else {
            if owner === voice, let item {
                NSStatusBar.system.removeStatusItem(item)
                self.item = nil
                owner = nil
            }
            return
        }
        owner = voice
        if item == nil {
            let entry = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            let menu = NSMenu()
            let stop = menu.addItem(withTitle: "停止 Daymark 录音", action: #selector(stopRecording), keyEquivalent: "")
            stop.target = self
            entry.menu = menu
            item = entry
        }
        let label = voice.state == .paused ? "录音已暂停" : "正在录音"
        item?.button?.image = NSImage(systemSymbolName: voice.state == .paused ? "pause.circle" : "record.circle",
                                      accessibilityDescription: label)
        item?.button?.title = " " + label
    }

    @objc private func stopRecording() { owner?.finish() }
}

private struct PhotoDropTarget: ViewModifier {
    let selectedDay: Date?
    @Environment(Library.self) private var library
    @Environment(Privacy.self) private var privacy
    @Environment(\.daymarkTheme) private var theme
    @State private var hovering = false
    @State private var pending = 0
    @State private var saved = 0
    @State private var failed = 0
    @State private var dismissNotice: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onDrop(of: [.image, .fileURL], isTargeted: $hovering, perform: receive)
            .overlay(alignment: .bottom) {
                if !privacy.locked {
                    if hovering {
                        RoundedRectangle(cornerRadius: 16).fill(theme.accent.opacity(0.08))
                            .overlay {
                                RoundedRectangle(cornerRadius: 16)
                                    .strokeBorder(theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                            }
                            .padding(8).allowsHitTesting(false)
                    }
                    if hovering || pending > 0 || saved + failed > 0 {
                        Label(notice, systemImage: hovering ? "photo.badge.plus" :
                                pending > 0 ? "tray.and.arrow.down" : failed > 0 ? "exclamationmark.triangle" : "checkmark.circle.fill")
                            .font(.headline).padding(.horizontal, 18).padding(.vertical, 11)
                            .background(.regularMaterial, in: Capsule())
                            .shadow(color: .black.opacity(0.1), radius: 8, y: 3)
                            .padding(.bottom, 24).allowsHitTesting(false)
                    }
                }
            }
    }

    private var notice: String {
        if hovering { return "松开即可将照片保存为新记录" }
        if pending > 0 { return "正在保存照片…" }
        if failed == 0 { return saved == 1 ? "照片已保存到时间线" : "已保存 \(saved) 条照片记录" }
        return (saved > 0 ? "已保存 \(saved) 条，" : "") + "\(failed) 项未保存，请检查图片格式、大小和可用空间"
    }

    private func receive(_ providers: [NSItemProvider]) -> Bool {
        guard library.ready, !privacy.locked, !providers.isEmpty else { return false }
        let date = selectedDay.flatMap { Calendar.current.isDateInToday($0) ? nil : $0 } ?? Date()
        dismissNotice?.cancel()
        if pending == 0 { saved = 0; failed = 0 }
        pending += providers.count
        for provider in providers {
            DroppedPhoto.load(provider) { result in
                Task { @MainActor in await store(result, date: date) }
            }
        }
        return true
    }

    private func store(_ result: Result<VisualMedia, Error>, date: Date) async {
        do {
            let photo = try result.get()
            guard library.ready, !privacy.locked else { throw JournalError.invalid }
            let id = try await library.journal.add(.photo, text: "", date: date, media: photo.bytes,
                                                   queuePhoto: library.service.photoMode != .manual)
            saved += 1
            await library.refresh()
            if let event = library.events.first(where: { $0.id == id }) {
                await library.service.submit(event, automaticRequest: true)
            }
        } catch { failed += 1 }
        pending -= 1
        guard pending == 0 else { return }
        dismissNotice = Task {
            do { try await Task.sleep(for: .seconds(failed > 0 ? 5 : 2)) } catch { return }
            saved = 0
            failed = 0
        }
    }
}
