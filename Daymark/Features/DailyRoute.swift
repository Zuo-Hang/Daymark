import SwiftUI
import MapKit
import CoreLocation

#if os(iOS)
import UIKit
import CoreMotion

@MainActor final class RouteLaunch: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        RouteRecorder.shared.resume()
        return true
    }
}

@MainActor @Observable final class RouteRecorder: NSObject, @preconcurrency CLLocationManagerDelegate {
    static let shared = RouteRecorder()
    private let manager = CLLocationManager()
    private let folder = URL.applicationSupportDirectory.appendingPathComponent("RouteInbox", isDirectory: true)
    private weak var library: Library?
    private var flushing = false
    private var more = false
    private(set) var enabled = UserDefaults.standard.bool(forKey: "route.enabled")
    private(set) var permission = CLAuthorizationStatus.notDetermined
    private(set) var issue: String?

    private let tracker = CLLocationManager()
    private let snapshot = CLLocationManager()
    private let activities = CMMotionActivityManager()
    private var tracking = false
    private var monitoring = false
    private var motionRunning = false
    private var activity: RouteMotion?
    private var activityAt: Date?
    private var motion = RouteMotion.unknown
    private var lastPoint: RoutePoint?
    private var idleTask: Task<Void,Never>?
    private var eventRequest: Date?
    private var foregroundRequest: Date?
    private(set) var reduced = false
    private(set) var motionAllowed = UserDefaults.standard.bool(forKey: "route.motion")
    private(set) var motionIssue: String?
    private(set) var mode = RouteMode.initial(saved: UserDefaults.standard.string(forKey: "route.mode"),
                                               previouslyEnabled: UserDefaults.standard.bool(forKey: "route.enabled"))
    private(set) var plan = RoutePlan.make(.saver, motion: .unknown, battery: -1, charging: false, lowPower: false, reduced: false)

    func resume() {
        for sensor in [manager, tracker, snapshot] { sensor.delegate = self }
        tracker.showsBackgroundLocationIndicator = true
        tracker.pausesLocationUpdatesAutomatically = true
        for name in [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification,
                     Notification.Name.NSProcessInfoPowerStateDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(powerChanged), name: name, object: nil)
        }
        configure()
    }

    @objc private func powerChanged() { configure() }

    func setMode(_ newMode: RouteMode) {
        mode = newMode
        UserDefaults.standard.set(newMode.rawValue, forKey: "route.mode")
        motion = .unknown
        activity = nil
        configure()
        resetIdleTimer()
    }

    func setMotion(_ use: Bool) {
        motionAllowed = use
        UserDefaults.standard.set(use, forKey: "route.motion")
        motionIssue = nil
        activity = nil
        motion = .unknown
        configure()
    }

    func setEnabled(_ value: Bool) {
        if value && !enabled {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "route.since")
            UserDefaults.standard.set(mode.rawValue, forKey: "route.mode")
        }
        enabled = value
        UserDefaults.standard.set(value, forKey: "route.enabled")
        issue = nil
        if value && manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        configure()
    }

    func allowBackground() { manager.requestAlwaysAuthorization() }

    func activate(_ library: Library?) {
        self.library = library
        if library != nil && motion == .still { motion = .unknown; activity = nil }
        configure()
        if library != nil { flush() }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { configure() }

    private var authorized: Bool {
        enabled && (permission == .authorizedAlways || (permission == .authorizedWhenInUse && library != nil))
    }

    private var conserving: Bool {
        let device = UIDevice.current
        return ProcessInfo.processInfo.isLowPowerModeEnabled ||
            (device.batteryState != .charging && device.batteryState != .full &&
                device.batteryLevel >= 0 && device.batteryLevel < 0.2)
    }

    private func configure() {
        permission = manager.authorizationStatus
        reduced = manager.accuracyAuthorization == .reducedAccuracy
        let background = enabled && permission == .authorizedAlways
        if background != monitoring {
            monitoring = background
            if background {
                if CLLocationManager.significantLocationChangeMonitoringAvailable() {
                    manager.startMonitoringSignificantLocationChanges()
                }
                manager.startMonitoringVisits()
            } else {
                manager.stopMonitoringSignificantLocationChanges()
                manager.stopMonitoringVisits()
            }
        }
        let device = UIDevice.current
        let monitorPower = authorized && mode != .saver
        if device.isBatteryMonitoringEnabled != monitorPower { device.isBatteryMonitoringEnabled = monitorPower }
        let charging = device.batteryState == .charging || device.batteryState == .full
        plan = RoutePlan.make(mode, motion: motion, battery: Double(device.batteryLevel), charging: charging,
                              lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, reduced: reduced)
        updateMotion(authorized && mode == .adaptive && motionAllowed && !conserving && !reduced)
        if !authorized || mode == .saver || conserving || reduced {
            snapshot.stopUpdatingLocation()
            eventRequest = nil
        }
        let run = authorized && plan.continuous
        if !run && tracking {
            tracker.stopUpdatingLocation()
            tracking = false
            idleTask?.cancel()
        }
        tracker.allowsBackgroundLocationUpdates = run && background
        if !authorized {
            manager.stopUpdatingLocation()
            lastPoint = nil
            foregroundRequest = nil
            motion = .unknown
            return
        }
        if run {
            tracker.desiredAccuracy = plan.accuracy
            tracker.distanceFilter = plan.spacing
            if !tracking {
                tracking = true
                tracker.startUpdatingLocation()
                resetIdleTimer()
            }
        } else if library != nil && Date().timeIntervalSince(foregroundRequest ?? .distantPast) > 900 {
            foregroundRequest = Date()
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.requestLocation()
        }
    }

    private func resetIdleTimer() {
        idleTask?.cancel()
        guard mode == .adaptive && tracking else { return }
        idleTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(180)) } catch { return }
            guard let self, self.mode == .adaptive, self.tracking else { return }
            self.motion = .still
            self.configure()
        }
    }

    private func updateMotion(_ use: Bool) {
        let status = CMMotionActivityManager.authorizationStatus()
        let available = CMMotionActivityManager.isActivityAvailable() && status != .denied && status != .restricted
        motionIssue = use && !available ? "运动识别不可用，改用定位速度估计。" : nil
        if !use || !available {
            if motionRunning { activities.stopActivityUpdates(); motionRunning = false }
            activity = nil
            return
        }
        guard !motionRunning, status == .authorized || library != nil else { return }
        motionRunning = true
        activities.startActivityUpdates(to: .main) { [weak self] value in
            guard let value, value.confidence != .low else { return }
            let kind: RouteMotion
            if value.automotive { kind = .car }
            else if value.cycling { kind = .bike }
            else if value.walking || value.running { kind = .foot }
            else if value.stationary { kind = .still }
            else { return }
            Task { @MainActor in
                guard let self, self.motionRunning else { return }
                self.activity = kind
                self.activityAt = Date()
                self.motion = kind
                self.configure()
            }
        }
    }

    func captureEvent(at date: Date) {
        guard authorized, !reduced, !conserving, mode != .saver, abs(date.timeIntervalSinceNow) <= 600 else { return }
        eventRequest = Date()
        snapshot.desiredAccuracy = kCLLocationAccuracyBest
        snapshot.requestLocation()
    }

    func locationManagerDidPauseLocationUpdates(_ sensor: CLLocationManager) {
        guard sensor === tracker, mode == .adaptive else { return }
        motion = .still
        configure()
    }

    func locationManager(_ sensor: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard authorized else { return }
        let event = sensor === snapshot
        if event {
            guard let start = eventRequest, start.timeIntervalSinceNow > -60, !reduced, !conserving else { return }
            eventRequest = nil
        }
        for fix in locations {
            guard fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= 3000 else { continue }
            if event && abs(fix.timestamp.timeIntervalSinceNow) > 30 { continue }
            if sensor === tracker && !tracking { continue }
            if mode == .adaptive && !event && abs(fix.timestamp.timeIntervalSinceNow) < 120 {
                let recent = Date().timeIntervalSince(activityAt ?? .distantPast) < 180
                let next = RouteMotion.estimate(speed: fix.speed, activity: recent ? activity : nil)
                if next != motion { motion = next; configure() }
            }
            let foreground = event || (sensor === manager && abs((foregroundRequest ?? .distantPast).timeIntervalSince(fix.timestamp)) < 60)
            save(fix.coordinate, fix.horizontalAccuracy, fix.timestamp, foreground ? .foreground : .movement,
                 fix: fix, event: event)
        }
        flush()
    }

    func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        guard authorized else { return }
        if visit.departureDate != .distantFuture {
            save(visit.coordinate, visit.horizontalAccuracy, visit.departureDate, .departure)
            if mode == .adaptive { motion = .unknown; activity = nil; configure() }
        } else if visit.arrivalDate != .distantPast {
            save(visit.coordinate, visit.horizontalAccuracy, visit.arrivalDate, .arrival)
        }
        flush()
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if enabled { issue = "这次定位未成功，等待系统下一次更新。" }
    }

    private func save(_ coordinate: CLLocationCoordinate2D, _ accuracy: Double, _ date: Date, _ kind: RoutePoint.Kind, fix: CLLocation? = nil, event: Bool = false) {
        guard enabled, manager.authorizationStatus == .authorizedAlways ||
                (manager.authorizationStatus == .authorizedWhenInUse && library != nil),
              date.timeIntervalSince1970 >= UserDefaults.standard.double(forKey: "route.since"),
              date.timeIntervalSinceNow < 60 else { return }
        var info = RouteSampleInfo(device: UIDevice.current.model, source: "CoreLocation", coordinateSystem: "WGS84")
        if let fix {
            if fix.verticalAccuracy >= 0 { info.altitude = fix.altitude; info.verticalAccuracy = fix.verticalAccuracy }
            if fix.speed >= 0 { info.speed = fix.speed }
            if fix.course >= 0 { info.course = fix.course }
        }
        let point = RoutePoint(id: UUID(), timestamp: date, offset: TimeZone.current.secondsFromGMT(for: date),
                               latitude: coordinate.latitude, longitude: coordinate.longitude, accuracy: accuracy, kind: kind, sample: info)
        guard point.valid else { return }
        if fix != nil && !plan.accepts(point, after: lastPoint, event: event) { return }
        do {
            var url = folder
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try url.setResourceValues(flags)
            let file = folder.appendingPathComponent(point.id.uuidString)
            try JSONEncoder().encode(point).write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen])
            if fix != nil {
                lastPoint = point
                resetIdleTimer()
            }
            issue = nil
        } catch { issue = "无法暂存位置，请检查设备空间。" }
    }

    func clearPending() throws {
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    private func flush() {
        if flushing { more = true; return }
        guard let library, UIApplication.shared.isProtectedDataAvailable,
              FileManager.default.fileExists(atPath: folder.path) else { return }
        flushing = true
        Task {
            defer {
                flushing = false
                if more { more = false; flush() }
            }
            do {
                let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                for offset in stride(from: 0, to: files.count, by: 256) {
                    guard self.library != nil else { break }
                    let batch = Array(files[offset..<min(offset + 256, files.count)])
                    let decoded = await Task.detached(priority: .utility) {
                        batch.compactMap { file -> (URL,RoutePoint)? in
                            guard let point = try? JSONDecoder().decode(RoutePoint.self, from: Data(contentsOf: file)),
                                  point.valid, point.id.uuidString == file.lastPathComponent else { return nil }
                            return (file,point)
                        }
                    }.value
                    guard self.library != nil else { break }
                    if decoded.count != batch.count { issue = "部分位置尚未读取，已保留。" }
                    do {
                        try await library.journal.importRoutes(decoded.map { $0.1 })
                        for (file,_) in decoded { try FileManager.default.removeItem(at: file) }
                    } catch { issue = "有位置尚未入库，已保留，稍后重试。" }
                }
                if !files.isEmpty { await library.refresh() }
            } catch { issue = "位置暂存目录暂不可读。" }
        }
    }
}

struct RouteControls: View {
    private let recorder = RouteRecorder.shared
    var body: some View {
        VStack(alignment: .leading, spacing: DS.gap) {
            Toggle("位置记录", isOn: Binding(get: { recorder.enabled }, set: recorder.setEnabled))
            if recorder.enabled {
                Picker("采样模式", selection: Binding(get: { recorder.mode }, set: recorder.setMode)) {
                    ForEach(RouteMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                }
                if recorder.mode == .adaptive {
                    Toggle("运动与健身辅助", isOn: Binding(get: { recorder.motionAllowed }, set: recorder.setMotion))
                    Text("默认用速度估计。允许后可结合运动状态识别步行、骑行、乘车和静止，不保存运动历史。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let warning = recorder.motionIssue { Text(warning).font(.footnote) }
                }
                if recorder.permission == .authorizedAlways || recorder.permission == .authorizedWhenInUse {
                    Label(recorder.plan.status, systemImage: recorder.plan.continuous ? "location" : "leaf")
                    if recorder.plan.continuous {
                        Text("移动约 \(Int(recorder.plan.spacing)) 米请求更新 · " +
                             (recorder.plan.accuracy < 0 ? "尽可能精确" : "目标精度约 \(Int(recorder.plan.accuracy)) 米"))
                    } else {
                        Text("依赖系统位置变化和停留通知，使用期间可补点。")
                    }
                }
                Text("自适应静止时暂停主动采样。日常约 150 米、精细约 40 米、高精度约 8 米，越密越耗电。低电量模式或未充电且低于 20% 时省电。")
                    .font(.footnote).foregroundStyle(.secondary)
                switch recorder.permission {
                case .authorizedAlways:
                    Label("已允许后台记录", systemImage: "location.fill")
                case .authorizedWhenInUse:
                    Text("目前只在使用 App 时取点。后台记录需要「始终」授权。")
                    Button("允许后台记录") { recorder.allowBackground() }
                case .notDetermined: Text("等待定位授权")
                default: Text("系统未授权定位")
                }
                if recorder.permission != .authorizedAlways || recorder.reduced {
                    Link("系统设置", destination: URL(string: UIApplication.openSettingsURLString)!)
                }
                if let issue = recorder.issue { Text(issue).foregroundStyle(.orange) }
            }
            Text("开启后可在后台记录行程。非省电模式下，拍照、录音和写文字时可单独请求精确定位。已授权的同步设备及备份会包含坐标。关闭后停止采集，保留已有记录。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
#endif

private enum MapLayer: String, CaseIterable {
    case standard = "标准", satellite = "卫星", hybrid = "混合", terrain = "立体"
    var style: MapStyle {
        switch self {
        case .standard: .standard
        case .satellite: .imagery
        case .hybrid: .hybrid
        case .terrain: .standard(elevation: .realistic)
        }
    }
}

private enum Density: String, CaseIterable {
    case path = "轨迹", visits = "到访", dwell = "停留", photos = "摄影", notes = "文字", memories = "记忆"
    func weight(_ p: FootprintPlace) -> Double {
        switch self {
        case .path: 0
        case .visits: Double(p.visits)
        case .dwell: p.dwell
        case .photos: Double(p.events.filter(\.isPhoto).count)
        case .notes: Double(p.events.filter { $0.source == .text }.count)
        case .memories: Double(p.events.count)
        }
    }
}

private enum FootprintRange: String, CaseIterable {
    case day = "日", week = "周", month = "月", year = "年", all = "全部", trip = "区间"
    func interval(_ date: Date, until end: Date) -> DateInterval? {
        var cal = RoutePoint.calendar
        cal.firstWeekday = 2
        switch self {
        case .day: return cal.dateInterval(of: .day, for: date)
        case .week: return cal.dateInterval(of: .weekOfYear, for: date)
        case .month: return cal.dateInterval(of: .month, for: date)
        case .year: return cal.dateInterval(of: .year, for: date)
        case .all: return nil
        case .trip: return DateInterval(start: date, end: max(date,end).addingTimeInterval(86400))
        }
    }
}

struct DailyRoute: View {
    @Environment(Library.self) private var library
    @Environment(\.daymarkTheme) private var theme
    @Environment(\.scenePhase) private var phase
    @State private var day: Date?
    @State private var end = RoutePoint.today(Date())
    @State private var period = FootprintRange.day
    @State private var camera: MapCameraPosition = .automatic
    @State private var focus: UUID?
    @State private var initial: UUID?
    @State private var deleting = false
    @State private var issue: String?
    @State private var layer = MapLayer.standard
    @State private var density = Density.path
    @State private var clean = false
    @State private var query = ""
    @State private var notes: [UUID:String] = [:]
    @State private var prepared: FootprintIndex?
    private struct Selection: Equatable {
        let events: [LifeEvent]
        let interval: DateInterval?
        let filtered: Bool
    }
    @State private var playing = false
    @State private var speed = 1
    @State private var exportFormat = RouteExport.gpx
    @State private var exporting = false
    @State private var document: FootprintDocument?
    @State private var confirmation = false
    @State private var preparing = false

    init(day: Date? = nil, initial: UUID? = nil) {
        _day = State(initialValue: day)
        _initial = State(initialValue: initial)
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            let today = RoutePoint.today(context.date)
            let all = Array(library.events.compactMap(\.routePoint).reversed())
            let selected = day ?? all.last?.day ?? today
            let interval = period.interval(selected, until: end)
            let raw = all.filter { p in interval.map { p.day >= $0.start && p.day < $0.end } ?? true }
            let points = clean ? RoutePoint.cleaned(raw) : raw
            let selection = Selection(events: library.events, interval: interval, filtered: clean)
            VStack(spacing: 0) {
                controls(selected, today, days: Set(all.map(\.day)), raw: raw)
                    .padding(.horizontal, DS.inset).padding(.vertical, DS.gap)
                Divider()
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: DS.gap) {
                            if raw.isEmpty {
                                ContentUnavailableView("这段时间没有足迹", systemImage: "map",
                                    description: Text("在 iPhone 开启位置记录，或选择其他日期。"))
                            } else if points.isEmpty {
                                Button("定位误差较大，查看原始点") { clean = false }
                            } else if let index = prepared, index.points == points {
                                routeMap(index).id("map")
                                summary(index)
                                playback(points)
                                if let focus, let group = index.placeIndex[focus], let point = points.first(where: { $0.id == focus }) {
                                    FootprintPanel(point: point, place: index.places[group],
                                                   note: Binding(get: { notes[point.id] ?? "" }, set: { notes[point.id] = $0 })).id(point.id)
                                }
                                pointList(index, scroll)
                            } else { ProgressView("整理足迹") }
                            if let issue { Text(issue).foregroundStyle(.secondary) }
                            #if os(iOS)
                            DisclosureGroup("位置记录设置") { RouteControls() }
                            #endif
                            if period == .day && !raw.isEmpty {
                                Button("删除本机这一天的轨迹", role: .destructive) { deleting = true }
                                    .confirmationDialog("删除这一天的所有原始点？独立记忆及其他设备保留副本。", isPresented: $deleting, titleVisibility: .visible) {
                                        Button("删除轨迹", role: .destructive) {
                                            day = selected
                                            Task {
                                                do { try await library.remove(Set(raw.map(\.id))) }
                                                catch { issue = "删除失败，请重试。" }
                                            }
                                        }
                                    }
                            }
                        }.padding(DS.inset)
                    }
                }
            }
            .task(id: selection) {
                let job = Task.detached(priority: .userInitiated) {
                    FootprintIndex(all: all, selected: points, events: selection.events)
                }
                let index = await job.value
                guard !Task.isCancelled else { return }
                prepared = index
            }
            .onChange(of: points.map(\.id)) { _, _ in playing = false }
        }
        .onDisappear { playing = false }
        .onChange(of: layer) { _, style in
            if style == .terrain, let index = prepared, let point = index.points.first(where: { $0.id == focus }) ?? index.points.first {
                camera = .camera(MapCamera(centerCoordinate: point.coordinate, distance: 1800, heading: 0, pitch: 55))
            } else if let index = prepared { fit(index.points) }
        }
        .onChange(of: phase) { _, phase in if phase != .active { playing = false } }
        .fileExporter(isPresented: $exporting, document: document, contentType: exportFormat.type,
                      defaultFilename: "Daymark." + exportFormat.rawValue) { result in
            document = nil
            if case .failure = result { issue = "导出失败，请重试。" }
        }
        .pageTitle("足迹")
    }

    private func controls(_ selected: Date, _ today: Date, days: Set<Date>, raw: [RoutePoint]) -> some View {
        VStack(spacing: DS.gap) {
            Picker("时间范围", selection: $period) {
                ForEach(FootprintRange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack {
                if period != .all {
                    DatePicker("日期", selection: Binding(get: { selected }, set: { day = RoutePoint.calendar.startOfDay(for: $0) }),
                               displayedComponents: .date).labelsHidden()
                    if period == .trip {
                        DatePicker("截至", selection: Binding(get: { max(selected,end) }, set: { end = $0 }),
                                   in: selected..., displayedComponents: .date).labelsHidden()
                    } else {
                        Button("今天") { day = today; period = .day }
                    }
                }
                Spacer()
                Menu {
                    ForEach(days.sorted(by: >), id: \.self) { date in
                        Button(dayLabel(date)) { day = date; period = .day }
                    }
                } label: { Image(systemName: "calendar") }.disabled(days.isEmpty).accessibilityLabel("有记录的日期")
                Menu {
                    Picker("底图", selection: $layer) {
                        ForEach(MapLayer.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("图层", selection: $density) {
                        ForEach(Density.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("过滤误差和漂移", isOn: $clean)
                } label: { Image(systemName: "square.3.layers.3d") }.accessibilityLabel("底图与热力图")
                Menu {
                    ForEach(RouteExport.allCases, id: \.self) { format in
                        Button(format.rawValue.uppercased()) { exportFormat = format; confirmation = true }
                    }
                } label: { Image(systemName: "square.and.arrow.up") }
                .disabled(raw.isEmpty || preparing).accessibilityLabel("导出原始轨迹")
                .confirmationDialog("将所选期间的全部 \(raw.count) 个原始坐标和时间明文导出？包含过滤隐藏的点。", isPresented: $confirmation, titleVisibility: .visible) {
                    Button("导出 " + exportFormat.rawValue.uppercased()) {
                        let format = exportFormat
                        preparing = true
                        Task {
                            defer { preparing = false }
                            do {
                                let bytes = try await Task.detached { try format.data(raw) }.value
                                document = FootprintDocument(bytes)
                                exporting = true
                            } catch { issue = "未能生成文件。" }
                        }
                    }
                }
            }.environment(\.timeZone, RoutePoint.calendar.timeZone)
                .onChange(of: selected, initial: true) { _, value in end = max(end,value) }
        }
    }

    private func summary(_ index: FootprintIndex) -> some View {
        VStack(alignment: .leading, spacing: DS.feedGap) {
            Text("\(index.places.count) 个区域 · \(String(format: "%.1f",index.distance/1000)) km · \(index.links.values.reduce(0) { $0 + $1.count }) 条记忆").font(.headline)
            Text("\(clean ? "已过滤" : "原始") · \(index.points.count) 个点 · \(index.paths.count) 段 · 03:00 切日")
            Text(density == .path ? "虚线为采样点直线估算。跨日、间隔超 2 小时或异常定位处断开。" :
                "\(density.rawValue)热力 · 色块按所选期间相对权重显示，零值不显示。")
        }.font(.caption).foregroundStyle(.secondary)
    }

    private func center(_ p: RoutePoint) {
        focus = p.id
        let width = max(1500, p.accuracy * 4)
        camera = .region(.init(center: p.coordinate, latitudinalMeters: width, longitudinalMeters: width))
    }

    private func playback(_ points: [RoutePoint]) -> some View {
        let index = points.firstIndex { $0.id == focus } ?? 0
        return VStack(alignment: .leading) {
            if points.count > 1 {
                HStack {
                    Button { if index == points.count - 1 || focus == nil { center(points[0]) }; playing.toggle() }
                        label: { Image(systemName: playing ? "pause.fill" : "play.fill") }
                        .accessibilityLabel(playing ? "暂停" : "逐点回放")
                    Slider(value: Binding(get: { Double(index) }, set: { value in
                        playing = false; center(points[Int(value)])
                    }), in: 0...Double(points.count - 1), step: 1)
                    Button("\(speed)×") { speed = speed == 4 ? 1 : speed * 2 }
                    Button("全程") { playing = false; fit(points) }
                }
                if index > 0 && points[index].breaksTrail(after: points[index-1]) {
                    Label("这一段缺少连续轨迹，已跳至下一点", systemImage: "ellipsis").font(.caption)
                }
            }
        }.task(id: "\(playing)-\(speed)-\(index)") {
            guard playing, index+1 < points.count else { playing = false; return }
            do { try await Task.sleep(for: .milliseconds(1800 / speed)) } catch { return }
            guard playing else { return }
            center(points[index+1])
        }
    }

    private func pointList(_ index: FootprintIndex, _ scroll: ScrollViewProxy) -> some View {
        LazyVStack(spacing: DS.gap) {
            TextField("搜索地点备注、记忆、日期或坐标", text: $query).textFieldStyle(.roundedBorder)
            ForEach(Array(index.points.enumerated()), id: \.element.id) { i,p in
                let group = index.places[index.placeIndex[p.id]!]
                if query.isEmpty || (p.dateLabel + p.kind.title + p.locationLabel).localizedStandardContains(query)
                    || group.events.contains(where: { $0.searchableText.localizedStandardContains(query) }) {
                    Button {
                        playing = false
                        center(p)
                        scroll.scrollTo("map", anchor: .top)
                    } label: {
                        HStack {
                            Text("\(i+1)").font(.caption.bold()).foregroundStyle(theme.accent)
                            VStack(alignment: .leading) {
                                Text(period == .day ? p.clock : p.dateLabel).monospacedDigit()
                                Text(group.label ?? p.locationLabel).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(p.kind.title)
                            Text("±\(Int(p.accuracy)) m").font(.caption).foregroundStyle(.secondary)
                        }.padding(DS.gap).contentShape(Rectangle())
                            .background(focus == p.id ? theme.accent.opacity(0.12) : DS.surface,
                                        in: RoundedRectangle(cornerRadius: DS.radius))
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    private func dayLabel(_ date: Date) -> String {
        let parts = RoutePoint.calendar.dateComponents([.year,.month,.day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    private func fit(_ points: [RoutePoint]) {
        focus = nil
        guard let first = points.first else { camera = .automatic; return }
        var bounds = MKMapRect.null
        for point in points {
            let center = MKMapPoint(point.coordinate)
            let radius = max(350, point.accuracy) * MKMapPointsPerMeterAtLatitude(point.latitude)
            bounds = bounds.union(MKMapRect(x: center.x - radius, y: center.y - radius,
                                           width: radius * 2, height: radius * 2))
        }
        if bounds.isNull || bounds.isEmpty || !bounds.width.isFinite || !bounds.height.isFinite {
            camera = .region(.init(center: first.coordinate, latitudinalMeters: 3000, longitudinalMeters: 3000))
        } else {
            camera = .rect(bounds.insetBy(dx: -max(bounds.width * 0.18, bounds.height * 0.12),
                                          dy: -max(bounds.height * 0.6, bounds.width * 0.25)))
        }
    }

    private func routeMap(_ index: FootprintIndex) -> some View {
        let weights = index.places.map(density.weight)
        let peak = max(1, weights.max() ?? 1)
        return Map(position: $camera) {
            if density == .path {
                ForEach(Array(index.paths.enumerated()), id: \.offset) { _, path in
                    if path.count > 1 {
                        MapPolyline(coordinates: path.map(\.coordinate))
                            .stroke(theme.accent, style: StrokeStyle(lineWidth: 3, dash: [6,5]))
                    }
                }
                ForEach(Array(index.points.enumerated()), id: \.element.id) { i,p in
                    if i.isMultiple(of: max(1, index.points.count / 100)) || i == index.points.count-1 || focus == p.id {
                        Annotation(index.points.count <= 15 ? p.clock : "", coordinate: p.coordinate) {
                            Button { playing = false; focus = p.id } label: {
                                Text("\(i+1)").font(.caption.bold()).foregroundStyle(.white)
                                    .padding(5).frame(minWidth: 26, minHeight: 26)
                                    .background(i == 0 ? Color.green : i == index.points.count-1 ? Color.red : theme.accent, in: Circle())
                                    .overlay(Circle().stroke(.white, lineWidth: focus == p.id ? 4 : 1))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            } else {
                ForEach(Array(index.places.enumerated()), id: \.element.id) { i, place in
                    if weights[i] > 0 {
                        let value = sqrt(weights[i]/peak)
                        MapCircle(center: place.center.coordinate, radius: 125 + value * 260)
                            .foregroundStyle(Color.orange.opacity(0.18 + 0.4 * value))
                        MapCircle(center: place.center.coordinate, radius: 70 + value * 120)
                            .foregroundStyle(Color.red.opacity(0.2 + 0.55 * value))
                        Annotation(place.label ?? "", coordinate: place.center.coordinate) {
                            Button { playing = false; focus = place.id } label: {
                                Image(systemName: "mappin.circle.fill").font(.title3).foregroundStyle(.white)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .mapStyle(layer.style)
        .onChange(of: index.points.map(\.id), initial: true) { _, _ in
            if let id = initial, let p = index.points.first(where: { $0.id == id }) {
                center(p)
                initial = nil
            } else { fit(index.points) }
        }
        .frame(height: 330).clipShape(RoundedRectangle(cornerRadius: DS.radius))
        .overlay(alignment: .topLeading) {
            Text(density == .path ? "逐点轨迹" : density.rawValue + "热力")
                .font(.caption.bold()).padding(DS.gap).background(.regularMaterial, in: Capsule()).padding(DS.gap)
        }
    }
}

struct RouteRecap: View {
    @Environment(Library.self) private var library
    @Environment(\.daymarkTheme) private var theme
    var body: some View {
        TimelineView(.everyMinute) { context in
            let today = RoutePoint.today(context.date)
            let points = library.events.compactMap(\.routePoint)
            if let date = points.map(\.day).filter({ $0 < today }).max() {
                let samples = points.filter { $0.day == date }
                NavigationLink { DailyRoute(day: date) } label: {
                    HStack(spacing: DS.gap) {
                        Image(systemName: "map.fill").foregroundStyle(theme.accent)
                        Text(date, format: .dateTime.month().day())
                            .environment(\.timeZone, RoutePoint.calendar.timeZone)
                        Text("轨迹回顾").fontWeight(.medium)
                        Spacer()
                        Text("\(samples.count) 个点").foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.font(.subheadline).padding(DS.inset).background(DS.surface)
                }.buttonStyle(.plain)
            }
        }
    }
}
