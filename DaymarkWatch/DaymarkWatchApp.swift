import SwiftUI

@main struct DaymarkWatchApp: App {
    @StateObject private var store = WatchStore()
    @Environment(\.scenePhase) private var phase
    @State private var confirm = false

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                if let start = store.recording {
                    VStack(spacing: 8) {
                        Label("正在录音", systemImage: "waveform").foregroundStyle(.red)
                        Text(start, style: .timer).font(.title).monospacedDigit()
                            .multilineTextAlignment(.center)
                        Button("停止并保存", systemImage: "stop.fill") { store.stop() }
                            .tint(.red)
                        Text("最长 5 分钟").font(.caption2).foregroundStyle(.secondary)
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 6) {
                            Button(store.starting ? "准备中…" : "随手录音", systemImage: "mic.fill") {
                                Task { await store.start() }
                            }.tint(.purple).disabled(store.starting)
                            Button("标记当下", systemImage: "bookmark.fill") { store.mark() }
                            if !store.status.isEmpty { Text(store.status).font(.caption2) }
                            if store.damaged > 0 {
                                Text("有 \(store.damaged) 份草稿暂无法封存，已保留").foregroundStyle(.orange)
                            }
                            Text("待确认 \(store.pending) 条").foregroundStyle(.secondary)
                            if store.offered.isEmpty {
                                Text("请在配对的 iPhone 打开 Daymark").font(.caption2)
                            } else if store.bound != store.offered {
                                Button("连接此 iPhone") { confirm = true }
                            }
                            if !store.bound.isEmpty {
                                Button("暂停同步") { store.disconnect() }
                            }
                            Button("重试同步", systemImage: "arrow.clockwise") { store.resume() }
                        }.font(.footnote)
                    }.navigationTitle("Daymark")
                }
            }
            .onChange(of: phase, initial: true) { _, value in
                if value == .active { store.resume() }
                if value == .background { store.stop() }
            }
            .alert("同步至配对的 iPhone？", isPresented: $confirm) {
                Button("允许同步") { store.authorize() }
                Button("取消", role: .cancel) {}
            } message: { Text("将自动发送所有待同步及今后的录音和标记。确认手机保存后移除手表副本。") }
        }
        .backgroundTask(.watchConnectivity) { await store.handleConnectivity() }
    }
}
