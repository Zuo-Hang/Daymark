#if os(iOS)
import SwiftUI
import HealthKit
import MapKit

struct HealthPage: View {
    @Environment(Library.self) private var library
    @AppStorage("health.read.v1") private var enabled = false
    @Environment(\.scenePhase) private var phase
    @Environment(Privacy.self) private var privacy
    @State private var date = Date()
    @State private var day: BodyDay?
    @State private var asking = false
    @State private var issue: String?
    @State private var refresh = UUID()
    private let reader: any HealthReading = HealthReader()

    private var active: Bool { enabled && phase != .background && !privacy.locked }
    var body: some View {
        List {
            Section {
                if HKHealthStore.isHealthDataAvailable() {
                    Toggle(isOn: Binding(get: { enabled }, set: { value in
                        if value { request() } else {
                            library.healthImport.configure(false, routes: false, library: library)
                            enabled = false; day = nil; issue = nil
                        }
                    })) {
                        Label("读取 Apple 健康", systemImage: "heart.text.square")
                    }.disabled(asking)
                    if enabled {
                        DisclosureGroup("如何更改权限") {
                            Text("打开系统「健康」App，点右上角头像，在隐私下的 App 列表选择 Daymark，按需打开或关闭各项读取权限。返回后刷新即可。").font(.footnote)
                        }
                    }
                } else { Text("这台设备无法使用 Apple 健康。") }
                if let issue { Text(issue).foregroundStyle(.secondary) }
            } footer: {
                Text("只读 Apple 健康，包含已授权的手表、手机和其他来源。关闭读取会停止后续导入，已归档的样本仍保留。")
            }
            archiveControls
            if active {
                Section {
                    DatePicker("查看日期", selection: $date, in: ...Date(), displayedComponents: .date)
                    HStack {
                        Button("前一天") { move(-1) }
                        Spacer()
                        Button("今天") { date = Date() }
                        Spacer()
                        Button("后一天") { move(1) }.disabled(Calendar.current.isDateInToday(date))
                    }.buttonStyle(.borderless)
                } footer: {
                    Text("按当前时区查看。横线表示暂无可读数据，可能未授权、未同步或当天没有记录。")
                }
                if let day {
                    if !day.failed.isEmpty {
                        Section { Text("暂时无法读取：" + day.failed.joined(separator: "、")).font(.footnote) }
                    }
                    Section {
                        LabeledContent("睡眠总时长", value: duration(day.asleep))
                        ForEach(["核心","深度","快速眼动","未分期"], id: \.self) { name in
                            if let seconds = day.stages[name] {
                                LabeledContent(name, value: duration(seconds))
                            }
                        }
                    } header: { Label("睡眠", systemImage: "bed.double.fill") }
                    footer: { Text("前一天中午至当天中午。总时长合并重叠区间，不计清醒或仅卧床时间。不同来源的分期可能重叠。") }
                    Section("活动 · 当日累计") { metrics(day, cumulative: true) }
                    Section("身体指标 · 样本均值") { metrics(day, cumulative: false) }
                    Section {
                        if day.workouts.isEmpty { Text("暂无可读训练").foregroundStyle(.secondary) }
                        ForEach(day.workouts, id: \.uuid) { workout in
                            VStack(alignment: .leading, spacing: 6) {
                                LabeledContent(workoutName(workout), value: duration(workout.duration))
                                Text(workout.startDate.formatted(date: .omitted, time: .shortened) + " · " +
                                     workout.sourceRevision.source.name).font(.caption).foregroundStyle(.secondary)
                                WorkoutLine(reader: reader, workout: workout)
                            }
                        }
                    } header: { Label("体能训练", systemImage: "figure.run") }
                    footer: { Text("按训练开始日期归类。点击查看路线时另行请求权限，仅在本机绘制轨迹轮廓。") }
                } else { ProgressView("正在读取…") }
            }
        }
        .navigationTitle("每日健康")
        .toolbar {
            if active { Button("刷新", systemImage: "arrow.clockwise") { refresh = UUID() } }
        }
        .task(id: Load(date: date, active: active, token: refresh)) {
            day = nil
            guard active, phase == .active else { return }
            do {
                let value = try await reader.summary(HealthDay(date: date))
                try Task.checkCancellation()
                if active { day = value }
            } catch { if !Task.isCancelled { issue = "读取失败，请解锁设备后刷新。" } }
        }
        .onChange(of: phase) { old, new in
            if old == .background || (new == .active && day == nil) { refresh = UUID() }
        }
        .onDisappear { day = nil }
    }

    private var archiveControls: some View {
        let importer = library.healthImport
        return Section {
            if enabled {
                Toggle("保存全部历史并持续更新", isOn: Binding(get: { importer.enabled }, set: {
                    importer.configure($0, routes: false, library: library)
                }))
                if importer.enabled {
                    Toggle("同时保存训练路线", isOn: Binding(get: { importer.routes }, set: { include in
                        if !include { importer.configure(true, routes: false, library: library); return }
                        Task {
                            do {
                                try await reader.authorize(routes: true)
                                if enabled && importer.enabled { importer.configure(true, routes: true, library: library) }
                            } catch { issue = "未能请求路线权限。" }
                        }
                    }))
                    if importer.running { ProgressView() }
                    Text(importer.status).font(.footnote)
                    Button("检查新增样本") { importer.start(library) }.disabled(importer.running)
                    Button("重新扫描全部历史") { importer.start(library, reset: true) }.disabled(importer.running)
                }
            }
            NavigationLink { HealthArchivePage() } label: {
                LabeledContent("健康档案", value: library.health.count.formatted() + " 条")
            }
        } header: { Text("本机持久化") } footer: {
            Text("开启后将可读历史分批存入本机，回到前台继续。包括在备份和明文导出中，不参与 AI。系统撤权或删除不会清除独立副本。同步至 Mac 需在两端健康档案中开启。")
        }
    }

    private struct Load: Equatable { let date: Date; let active: Bool; let token: UUID }
    private func move(_ offset: Int) {
        if let next = Calendar.current.date(byAdding: .day, value: offset, to: date) { date = min(next, Date()) }
    }
    private func request() {
        asking = true
        issue = nil
        Task {
            defer { asking = false }
            do {
                try await reader.authorize(routes: false)
                enabled = true
                refresh = UUID()
            } catch { issue = "无法请求权限，请检查系统设置及应用签名。" }
        }
    }
    private func duration(_ seconds: TimeInterval?) -> String {
        guard let seconds else { return "—" }
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
    private func metrics(_ day: BodyDay, cumulative: Bool) -> some View {
        ForEach(BodyMetric.allCases.filter { $0.cumulative == cumulative }, id: \.self) { metric in
            LabeledContent(metric.rawValue, value: day.values[metric] ?? "—")
        }
    }
    private func workoutName(_ workout: HKWorkout) -> String {
        switch workout.workoutActivityType {
        case .walking: "步行"
        case .running: "跑步"
        case .hiking: "徒步"
        case .cycling: "骑行"
        case .swimming: "游泳"
        case .yoga: "瑜伽"
        case .traditionalStrengthTraining, .functionalStrengthTraining: "力量训练"
        default: "训练"
        }
    }
}

private struct WorkoutLine: View {
    let reader: any HealthReading
    let workout: HKWorkout
    @State private var lines: [[MKMapPoint]] = []
    @State private var loading = false
    @State private var message: String?
    var body: some View {
        Button("查看运动路线", systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
            loading = true
        }.disabled(loading).buttonStyle(.borderless)
        .task(id: loading) {
            guard loading else { return }
            defer { loading = false }
            lines = []
            message = nil
            do {
                try await reader.authorize(routes: true)
                try Task.checkCancellation()
                let paths = try await reader.tracks(for: workout)
                try Task.checkCancellation()
                lines = paths.filter { $0.count > 1 }.map { $0.map(MKMapPoint.init) }
                if lines.isEmpty { message = "没有可读的路线，可能未授权或训练未记录 GPS。" }
            } catch { if !Task.isCancelled { message = "暂时无法读取运动路线。" } }
        }
        if loading { ProgressView() }
        if let message { Text(message).font(.caption) }
        if !lines.isEmpty {
            Canvas { context, size in
                let bounds = lines.joined().reduce(CGRect.null) { rect, point in
                    rect.union(CGRect(x: point.x, y: point.y, width: 1, height: 1))
                }
                let scale = min((size.width-24)/bounds.width, (size.height-24)/bounds.height)
                for line in lines {
                    var path = Path()
                    path.addLines(line.map { CGPoint(x: ($0.x-bounds.midX)*scale + size.width/2,
                                                     y: ($0.y-bounds.midY)*scale + size.height/2) })
                    context.stroke(path, with: .color(.accentColor), lineWidth: 3)
                }
            }.frame(height: 165).accessibilityLabel("训练轨迹轮廓，北向上")
        }
    }
}
#endif
