import SwiftUI
#if os(iOS)
import ActivityKit
#endif

@MainActor @Observable final class Library {
    let sync = LocalSync()
    #if os(iOS)
    let healthImport = HealthImporter()
    let watchInbox = WatchInbox()
    #endif
    let journal: Journal
    let service: ProcessingService
    init() {
        let store = Journal(root: URL.applicationSupportDirectory.appendingPathComponent("Daymark-v1"))
        journal = store
        service = ProcessingService(journal: store)
    }
    private var loading: Task<Void,Never>?
    func load() async {
        if ready { return }
        if let loading { await loading.value; return }
        let task = Task { await self.openStore() }
        loading = task
        await task.value
        loading = nil
    }
    var health = HealthInventory()
    var healthError = false
    var empty: Bool { events.isEmpty && health.count == 0 && !healthError }
    func refreshHealth() async {
        do { health = try await journal.healthInfo(); healthError = false }
        catch { healthError = true }
    }
    func refresh() async {
        await refreshHealth()
        events = await journal.events
        await service.reload()
    }
    var events: [LifeEvent] = []
    var day = Date()
    var drafts: [AudioDraft] = []
    var draftError: String?
    func refreshDrafts() {
        do {
            drafts = try AudioDraft.scan().filter { $0.id != VoiceCapture.active?.draft?.id }
            draftError = nil
        } catch { draftError = "草稿暂不可读，请解锁后重试。" }
    }
    var ready = false
    var issue: String?
    private func openStore() async {
        do {
            try await journal.load()
            await refresh()
            #if os(iOS)
            for activity in Activity<RecordingAttributes>.activities where activity.attributes.sessionID != VoiceCapture.active?.draft?.id.uuidString {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            #endif
            refreshDrafts()
            ready = true
            service.start()
            issue = nil
        } catch { issue = error.localizedDescription }
    }
    func remove(_ ids: Set<UUID>, clearHealth: Bool = false) async throws {
        for id in ids {
            if let job = service.records[id]?.job { await service.cancel(job) }
        }
        do { try await journal.delete(ids, clearHealth: clearHealth); KitchenAlerts.cancel(ids) }
        catch JournalError.cleanup {
            events = await journal.events
            ready = false
            issue = JournalError.cleanup.localizedDescription
            throw JournalError.cleanup
        }
        await refresh()
    }
}

#if os(iOS)
@main
struct DaymarkApp: App {
    @UIApplicationDelegateAdaptor(RouteLaunch.self) private var routeLaunch
    @AppStorage(DaymarkTheme.preferenceKey) private var theme = DaymarkTheme.purple
    @State private var library = Library()
    @State private var privacy = Privacy()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            Group {
                if library.ready {
                    MainTabs()
                } else if let issue = library.issue {
                    ContentUnavailableView {
                        Label("无法打开资料库", systemImage: "lock.doc")
                    } description: { Text(issue) } actions: {
                        Button("重试") { Task { await library.load() } }
                    }
                } else { ProgressView("正在读取记录").task { await library.load() } }
            }
            .onChange(of: library.ready && !privacy.locked && phase == .active, initial: true) { _, active in
                library.sync.setActive(active, library: library)
                RouteRecorder.shared.activate(active ? library : nil)
                library.healthImport.setActive(active, library: library)
                library.watchInbox.setActive(active ? library : nil)
            }
            .environment(library).environment(privacy)
            .environment(\.daymarkTheme, theme).tint(theme.accent)
            .alert("处理提示", isPresented: Binding(get: { library.service.notice != nil },
                set: { if !$0 { library.service.notice = nil } })) {
                    Button("知道了") { library.service.notice = nil }
                } message: { Text(library.service.notice ?? "") }
            .overlay {
                if phase != .active || privacy.locked { LockScreen(privacy: privacy).environment(\.daymarkTheme, theme).tint(theme.accent) }
            }
            #if os(iOS)
            .onChange(of: phase) { _, value in
                if value == .background { privacy.enterBackground(); library.service.pause() }
                if value == .active {
                    if !library.ready { Task { await library.load() } }
                    library.service.foreground()
                }
            }
            .background { ShieldAnchor(privacy: privacy, phase: phase) }
            #endif
        }
        #if os(iOS)
        .backgroundTask(.appRefresh(ProcessingService.taskID)) {
            await library.load()
            await library.service.backgroundRun()
        }
        #endif
    }
}

private struct MainTabs: View {
    @Environment(\.daymarkTheme) private var theme
    @Environment(Library.self) private var library
    @State private var tab = 0
    @State private var restricted = false
    @State private var capture: CaptureKind?

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $tab) {
                Timeline(capture: $capture, restricted: $restricted).tag(0).toolbar(.hidden, for: .tabBar)
                Memories().tag(1).toolbar(.hidden, for: .tabBar)
                NavigationStack { DailyRoute() }.tag(2).toolbar(.hidden, for: .tabBar)
                Preferences().tag(3).toolbar(.hidden, for: .tabBar)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            Divider()
            HStack(spacing: 0) {
                destination(0, "时间线", "house")
                destination(1, "记忆", "magnifyingglass")
                Menu {
                    ForEach([CaptureKind.text, .photo, .audio, .file]) { kind in
                        Button { capture = kind } label: {
                            Label(kind == .photo ? "影像" : kind.title, systemImage: kind == .photo ? "photo.on.rectangle.angled" : kind.icon)
                        }
                    }
                } label: {
                    Image(systemName: "plus").font(.title2.bold()).foregroundStyle(theme.ink)
                        .frame(width: DS.control + 2, height: DS.control - 4)
                        .background(theme.swatch, in: RoundedRectangle(cornerRadius: 13))
                }.accessibilityLabel("新建记录").frame(maxWidth: .infinity)
                destination(2, "足迹", "map")
                destination(3, "设置", "gearshape")
            }
            .padding(.vertical, DS.gap / 2)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(uiColor: .systemBackground), ignoresSafeAreaEdges: .bottom)
        }
        .sheet(item: $capture) { kind in Composer(kind: kind, selectedDay: tab == 0 && restricted ? library.day : Date()) }
    }

    private func destination(_ index: Int, _ name: String, _ icon: String) -> some View {
        Button { tab = index } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 23, weight: tab == index ? .bold : .medium))
                    .symbolVariant(tab == index && index != 1 ? .fill : .none)
                    .overlay(alignment: .topTrailing) {
                        if index == 3 && !library.drafts.isEmpty {
                            Text(String(library.drafts.count)).font(.caption2).foregroundStyle(.white)
                                .padding(3).background(.red, in: Circle()).offset(x: 9, y: -6)
                        }
                    }

            }.frame(maxWidth: .infinity, minHeight: DS.control).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(tab == index ? theme.accent : Color.primary)
            .accessibilityLabel(name)
            .accessibilityAddTraits(tab == index ? .isSelected : [])
    }
}

#endif
