#if os(iOS)
import HealthKit
import CoreLocation

enum BodyMetric: String, CaseIterable {
    case steps = "步数", distance = "步行与跑步", energy = "活动能量", exercise = "锻炼时间"
    case pulse = "心率", rest = "静息心率", hrv = "心率变异性（SDNN）"
    case oxygen = "血氧饱和度", breathing = "呼吸频率", wrist = "睡眠手腕温度"

    var specification: (HKQuantityTypeIdentifier, HKUnit, String, Int) {
        switch self {
        case .steps: (.stepCount, .count(), "步", 0)
        case .distance: (.distanceWalkingRunning, .meterUnit(with: .kilo), "km", 2)
        case .energy: (.activeEnergyBurned, .kilocalorie(), "kcal", 0)
        case .exercise: (.appleExerciseTime, .minute(), "分钟", 0)
        case .pulse: (.heartRate, .count().unitDivided(by: .minute()), "次/分", 0)
        case .rest: (.restingHeartRate, .count().unitDivided(by: .minute()), "次/分", 0)
        case .hrv: (.heartRateVariabilitySDNN, .secondUnit(with: .milli), "ms", 1)
        case .oxygen: (.oxygenSaturation, .percent(), "%", 1)
        case .breathing: (.respiratoryRate, .count().unitDivided(by: .minute()), "次/分", 1)
        case .wrist: (.appleSleepingWristTemperature, .degreeCelsius(), "°C", 2)
        }
    }

    var cumulative: Bool { [.steps, .distance, .energy, .exercise].contains(self) }
    var type: HKQuantityType { HKQuantityType(specification.0) }
    func display(_ quantity: HKQuantity) -> String {
        let (_, unit, suffix, digits) = specification
        let number = quantity.doubleValue(for: unit) * (self == .oxygen ? 100 : 1)
        return number.formatted(.number.precision(.fractionLength(digits))) + " " + suffix
    }
}

struct BodyDay {
    var values: [BodyMetric:String] = [:]
    var asleep: TimeInterval?
    var stages: [String:TimeInterval] = [:]
    var workouts: [HKWorkout] = []
    var failed: [String] = []
}

protocol HealthReading {
    func authorize(routes: Bool) async throws
    func summary(_ day: HealthDay) async throws -> BodyDay
    func tracks(for workout: HKWorkout) async throws -> [[CLLocationCoordinate2D]]
}

struct HealthReader: HealthReading {
    private let store = HKHealthStore()
    private let sleepType = HKCategoryType(.sleepAnalysis)

    func authorize(routes: Bool) async throws {
        var types: Set<HKObjectType> = [HKObjectType.workoutType()]
        if routes {
            types.insert(HKSeriesType.workoutRoute())
        } else {
            types.insert(sleepType)
            for metric in BodyMetric.allCases { types.insert(metric.type) }
        }
        try await store.requestAuthorization(toShare: [], read: types)
    }

    func summary(_ day: HealthDay) async throws -> BodyDay {
        var result = BodyDay()
        let scope = HKQuery.predicateForSamples(withStart: day.activity.start, end: day.activity.end,
                                                 options: .strictStartDate)
        for metric in BodyMetric.allCases {
            try Task.checkCancellation()
            do {
                let query = HKStatisticsQueryDescriptor(
                    predicate: .quantitySample(type: metric.type, predicate: scope),
                    options: metric.cumulative ? .cumulativeSum : .discreteAverage)
                let stats = try await query.result(for: store)
                if let value = metric.cumulative ? stats?.sumQuantity() : stats?.averageQuantity() {
                    result.values[metric] = metric.display(value)
                }
            } catch let error as HKError where error.code == .errorNoData {
                continue
            } catch { result.failed.append(metric.rawValue) }
        }
        try Task.checkCancellation()
        do {
            let overlap = HKQuery.predicateForSamples(withStart: day.sleep.start, end: day.sleep.end)
            let query = HKSampleQueryDescriptor(predicates: [.categorySample(type: sleepType, predicate: overlap)],
                                                sortDescriptors: [])
            let samples = try await query.result(for: store)
            let labels: [HKCategoryValueSleepAnalysis:String] = [.asleepCore:"核心", .asleepDeep:"深度",
                                                                .asleepREM:"快速眼动", .asleepUnspecified:"未分期"]
            var grouped: [String:[DateInterval]] = [:]
            for sample in samples {
                guard let code = HKCategoryValueSleepAnalysis(rawValue: sample.value),
                      let label = labels[code], sample.endDate > sample.startDate else { continue }
                grouped[label, default: []].append(DateInterval(start: sample.startDate, end: sample.endDate))
            }
            result.asleep = day.asleep(grouped.values.flatMap { $0 })
            result.stages = grouped.compactMapValues(day.asleep)
        } catch { result.failed.append("睡眠") }
        try Task.checkCancellation()
        do {
            let query = HKSampleQueryDescriptor(predicates: [.workout(scope)],
                                                sortDescriptors: [SortDescriptor(\.startDate)])
            result.workouts = try await query.result(for: store)
        } catch { result.failed.append("体能训练") }
        return result
    }

    func tracks(for workout: HKWorkout) async throws -> [[CLLocationCoordinate2D]] {
        let linked = HKQuery.predicateForObjects(from: workout)
        let query = HKSampleQueryDescriptor(predicates: [.workoutRoute(linked)], sortDescriptors: [])
        var lines: [[CLLocationCoordinate2D]] = []
        for route in try await query.result(for: store) {
            var segment: [CLLocationCoordinate2D] = []
            var last: Date?
            for try await location in HKWorkoutRouteQueryDescriptor(route).results(for: store) {
                try Task.checkCancellation()
                guard CLLocationCoordinate2DIsValid(location.coordinate), location.horizontalAccuracy >= 0 else { continue }
                if let last, location.timestamp.timeIntervalSince(last) > 120 {
                    lines.append(segment)
                    segment = []
                }
                segment.append(location.coordinate)
                last = location.timestamp
            }
            if !segment.isEmpty { lines.append(segment) }
        }
        return lines
    }
}
#endif

#if os(iOS)
private extension BodyMetric {
    var archiveKind: HealthKind {
        switch self {
        case .steps: .steps
        case .distance: .distance
        case .energy: .energy
        case .exercise: .exercise
        case .pulse: .pulse
        case .rest: .rest
        case .hrv: .hrv
        case .oxygen: .oxygen
        case .breathing: .breathing
        case .wrist: .wrist
        }
    }
}

extension HealthReader {
    // Anchors belong to this phone and query type only. Never put them in backups.
    func importBatch(_ kind: HealthKind, journal: Journal, reset: Bool) async throws -> Int {
        let metric = BodyMetric.allCases.first { $0.archiveKind == kind }
        let type: HKSampleType
        switch kind {
        case .sleep: type = sleepType
        case .workout: type = HKObjectType.workoutType()
        case .route: type = HKSeriesType.workoutRoute()
        default:
            guard let metric else { throw JournalError.invalid }
            type = metric.type
        }
        var anchor: HKQueryAnchor?
        if !reset, let data = try await journal.healthAnchor(kind) {
            guard let saved = try NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data)
            else { throw JournalError.invalid }
            anchor = saved
        }
        let query = HKAnchoredObjectQueryDescriptor(predicates: [.sample(type: type)], anchor: anchor,
                                                     limit: kind == .route ? 1 : 512)
        let batch = try await query.result(for: store)
        try Task.checkCancellation()
        // An archive is an independent copy. System deletions don't erase saved records.
        let total = batch.addedSamples.count + batch.deletedObjects.count
        guard total > 0 else { return 0 }
        var rows: [HealthRecord] = []
        for sample in batch.addedSamples {
            let value: Double
            var code: Int?
            var points: [HealthRecord.Point]?
            if let metric, let quantity = sample as? HKQuantitySample {
                value = quantity.quantity.doubleValue(for: metric.specification.1) * (kind == .oxygen ? 100 : 1)
            } else if let sleep = sample as? HKCategorySample, kind == .sleep {
                value = sleep.endDate.timeIntervalSince(sleep.startDate)
                code = sleep.value
            } else if let workout = sample as? HKWorkout {
                code = Int(workout.workoutActivityType.rawValue)
                value = workout.duration
            } else if let route = sample as? HKWorkoutRoute {
                var track: [HealthRecord.Point] = []
                for try await location in HKWorkoutRouteQueryDescriptor(route).results(for: store) {
                    try Task.checkCancellation()
                    guard track.count < 100000 else { throw JournalError.invalid }
                    track.append(.init(time: location.timestamp.timeIntervalSince1970,
                                       latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                                       altitude: location.altitude, accuracy: location.horizontalAccuracy))
                }
                guard !track.isEmpty else { throw JournalError.missing }
                points = track
                value = Double(track.count)
            } else { throw JournalError.invalid }
            let source = sample.sourceRevision.source
            rows.append(HealthRecord(id: sample.uuid, kind: kind, start: sample.startDate.timeIntervalSince1970,
                end: sample.endDate.timeIntervalSince1970, source: source.name, bundle: source.bundleIdentifier,
                value: value, code: code, points: points))
        }
        let data = try NSKeyedArchiver.archivedData(withRootObject: batch.newAnchor, requiringSecureCoding: true)
        try Task.checkCancellation()
        try await journal.saveHealth(rows, kind: kind, anchor: data)
        return total
    }
}

@MainActor @Observable final class HealthImporter {
    private(set) var enabled = UserDefaults.standard.bool(forKey: "health.archive")
    private(set) var routes = UserDefaults.standard.bool(forKey: "health.archive.routes")
    private(set) var running = false
    private(set) var status = ""
    private var active = false
    private var task: Task<Void,Never>?
    private var generation = UUID()

    func setActive(_ value: Bool, library: Library) {
        active = value
        if value { start(library) } else { stop() }
    }
    func configure(_ value: Bool, routes: Bool, library: Library) {
        stop()
        enabled = value
        self.routes = value && routes
        UserDefaults.standard.set(enabled, forKey: "health.archive")
        UserDefaults.standard.set(self.routes, forKey: "health.archive.routes")
        if value { start(library) } else { status = "" }
    }
    private func stop() {
        generation = UUID()
        task?.cancel()
        task = nil
        running = false
    }
    func start(_ library: Library, reset: Bool = false) {
        guard enabled, active, !running, UserDefaults.standard.bool(forKey: "health.read.v1") else { return }
        running = true
        let token = generation
        let reader = HealthReader()
        task = Task {
            var open = HealthKind.allCases.filter { routes || $0 != .route }
            var failed: [String] = []
            var scanned = 0
            var first = reset
            repeat {
                var remaining: [HealthKind] = []
                for kind in open {
                    guard !Task.isCancelled else { return }
                    status = "正在检查" + kind.title + " · 已扫描 " + String(scanned) + " 项"
                    do {
                        let count = try await reader.importBatch(kind, journal: library.journal, reset: first)
                        if count > 0 { remaining.append(kind); scanned += count }
                    } catch { failed.append(kind.title) }
                }
                first = false
                open = remaining
                guard !Task.isCancelled else { return }
                await library.refreshHealth()
            } while !open.isEmpty
            guard generation == token else { return }
            running = false
            task = nil
            status = failed.isEmpty ? "已检查可读历史 · 本次扫描 " + String(scanned) + " 项" :
                "以下项目未完成，可重试：" + failed.joined(separator: "、")
        }
    }
}
#endif
