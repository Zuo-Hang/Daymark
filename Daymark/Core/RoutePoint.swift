import Foundation

struct RoutePoint: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        case foreground, movement, arrival, departure
        var title: String {
            switch self {
            case .foreground: "打开应用"
            case .movement: "位置变化"
            case .arrival: "到达"
            case .departure: "离开"
            }
        }
    }
    let id: UUID
    let timestamp: Date
    let offset: Int
    let latitude: Double
    let longitude: Double
    let accuracy: Double
    let kind: Kind

    var sample: RouteSampleInfo?

    var valid: Bool {
        (sample?.valid ?? true) && (-90...90).contains(latitude) && (-180...180).contains(longitude)
            && (0...3000).contains(accuracy) && (-50400...50400).contains(offset)
            && (0...32503680000).contains(timestamp.timeIntervalSince1970)
    }

    // The key is a Gregorian day label at UTC midnight, not the time of the sample.
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }
    static func day(_ time: Date, offset: Int) -> Date {
        calendar.startOfDay(for: time.addingTimeInterval(Double(offset - 3 * 3600)))
    }
    static func today(_ now: Date) -> Date {
        day(now, offset: TimeZone.current.secondsFromGMT(for: now))
    }
    var day: Date { Self.day(timestamp, offset: offset) }
    var clock: String {
        let time = timestamp.addingTimeInterval(Double(offset))
        let c = Self.calendar
        let hour = c.component(.hour, from: time)
        return (hour < 3 ? "次日 " : "") + String(format: "%02d:%02d", hour, c.component(.minute, from: time))
    }
    func repeats(_ previous: RoutePoint) -> Bool {
        let seconds = abs(timestamp.timeIntervalSince(previous.timestamp))
        let visit = kind == .arrival || kind == .departure
        guard seconds < (visit ? 60 : sample == nil ? 900 : 1), day == previous.day else { return false }
        let dy = (latitude - previous.latitude) * 111_320
        let dx = (longitude - previous.longitude) * 111_320 * cos(latitude * .pi / 180)
        if visit {
            return kind == previous.kind && seconds < 60 && hypot(dx,dy) < 150
        }
        // New samples have already passed the distance policy before staging.
        // Comparing every new fix with the whole day's path erased return trips.
        if sample != nil {
            return seconds < 1 && hypot(dx,dy) < 5 && accuracy >= previous.accuracy
        }
        return seconds < 900 && hypot(dx,dy) < 250
    }
}

// Targets for the Core Location adapter. Neither a delivery schedule nor an error bound.
enum RouteMode: String, CaseIterable {
    case adaptive, saver, daily, fine, precise
    var title: String {
        switch self {
        case .adaptive: "自适应"
        case .saver: "极致省电"
        case .daily: "日常记录"
        case .fine: "精细记录"
        case .precise: "高精度轨迹"
        }
    }

    static func initial(saved: String?, previouslyEnabled: Bool) -> Self {
        saved.flatMap(Self.init(rawValue:)) ?? (previouslyEnabled ? .saver : .adaptive)
    }
}

enum RouteMotion: String {
    case unknown = "移动状态待定", still = "静止", foot = "步行或跑步", bike = "骑行"
    case car = "乘车", fast = "高速移动"

    static func estimate(speed: Double, activity: Self?) -> Self {
        if speed >= 45 { return .fast }
        if speed >= 12 { return .car }
        if let activity, activity != .unknown, activity != .still || speed < 1 { return activity }
        if speed >= 3.5 { return .bike }
        if speed >= 0.6 { return .foot }
        return .unknown
    }
}

struct RoutePlan: Equatable {
    let accuracy: Double
    let spacing: Double
    let continuous: Bool
    let status: String

    static func make(_ mode: RouteMode, motion: RouteMotion, battery: Double,
                     charging: Bool, lowPower: Bool, reduced: Bool) -> Self {
        func passive(_ reason: String) -> Self {
            Self(accuracy: 100, spacing: 250, continuous: false, status: reason)
        }
        func tracking(_ accuracy: Double, _ meters: Double, _ reason: String) -> Self {
            Self(accuracy: accuracy, spacing: meters, continuous: true, status: reason)
        }
        if reduced { return passive("仅允许大致位置") }
        if lowPower || (!charging && battery >= 0 && battery < 0.2) { return passive("低电量省电") }
        switch mode {
        case .saver: return passive("极致省电")
        case .daily: return tracking(50, 150, mode.title)
        case .fine: return tracking(10, 40, mode.title)
        case .precise: return tracking(-1, 8, mode.title)
        case .adaptive:
            switch motion {
            case .still: return passive("静止省电")
            case .foot: return tracking(10, charging ? 30 : 45, motion.rawValue)
            case .bike: return tracking(10, charging ? 50 : 80, motion.rawValue)
            case .car: return tracking(charging ? 10 : 50, charging ? 100 : 150, motion.rawValue)
            case .fast: return tracking(100, charging ? 500 : 750, motion.rawValue)
            case .unknown: return tracking(50, charging ? 50 : 100, motion.rawValue)
            }
        }
    }

    func accepts(_ point: RoutePoint, after last: RoutePoint?, event: Bool) -> Bool {
        guard point.valid else { return false }
        guard let last, point.day == last.day else { return true }
        let dt = point.timestamp.timeIntervalSince(last.timestamp)
        guard dt > 0 else { return dt == 0 && event && point.accuracy < last.accuracy }
        if event || dt >= 900 { return true }
        if point.accuracy * 2 < last.accuracy && last.accuracy > accuracy { return true }
        return point.distance(to: last) >= max(spacing, min(point.accuracy, last.accuracy) * 0.75)
    }
}
