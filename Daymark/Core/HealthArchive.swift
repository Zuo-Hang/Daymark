import Foundation
import CryptoKit
import Compression

// Stable keys independent of HealthKit and the UI. Times are fractional Unix seconds.
enum HealthKind: String, Codable, CaseIterable {
    case steps, distance, energy, exercise, pulse, rest, hrv, oxygen, breathing, wrist
    case sleep, workout, route
    var title: String {
        switch self {
        case .steps: "步数"
        case .distance: "步行与跑步"
        case .energy: "活动能量"
        case .exercise: "锻炼时间"
        case .pulse: "心率"
        case .rest: "静息心率"
        case .hrv: "心率变异性（SDNN）"
        case .oxygen: "血氧饱和度"
        case .breathing: "呼吸频率"
        case .wrist: "睡眠手腕温度"
        case .sleep: "睡眠"
        case .workout: "体能训练"
        case .route: "训练路线"
        }
    }
    var unit: String {
        switch self {
        case .steps: "步"
        case .distance: "km"
        case .energy: "kcal"
        case .exercise: "min"
        case .pulse, .rest, .breathing: "次/分"
        case .hrv: "ms"
        case .oxygen: "%"
        case .wrist: "°C"
        case .sleep, .workout: "s"
        case .route: "点"
        }
    }
}

struct HealthRecord: Codable, Equatable, Identifiable {
    struct Point: Codable, Equatable {
        let time, latitude, longitude, altitude, accuracy: Double
    }
    let id: UUID
    let kind: HealthKind
    let start, end: Double
    let source, bundle: String
    let value: Double
    var code: Int?
    var points: [Point]?
    var date: Date { Date(timeIntervalSince1970: start) }
    func validate() throws {
        guard (-62135596800...253402300799).contains(start), end >= start, end <= 253402300799,
              value.isFinite, !source.isEmpty, source.utf8.count <= 512, !bundle.isEmpty, bundle.utf8.count <= 512,
              (kind == .sleep || kind == .workout) == (code != nil),
              (kind == .route) == (points != nil) else { throw JournalError.invalid }
        if let points {
            guard !points.isEmpty, points.count <= 100000, Double(points.count) == value,
                  points.allSatisfy({ (-90...90).contains($0.latitude) && (-180...180).contains($0.longitude) &&
                    $0.time.isFinite && $0.altitude.isFinite && $0.accuracy.isFinite }) else { throw JournalError.invalid }
        }
    }
}

struct HealthInventory: Equatable {
    var count = 0
    var first: Date?
    var last: Date?
}

// Bounded, independently readable raw DEFLATE blocks. Verify before inserting.
struct HealthBlock: Codable {
    let size: Int
    let digest: String
    let deflate: Data
    init(_ records: [HealthRecord]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(records)
        size = data.count
        guard size <= 20_000_000 else { throw JournalError.invalid }
        digest = Data(SHA256.hash(data: data)).base64EncodedString()
        deflate = try (data as NSData).compressed(using: .zlib) as Data
    }
    func records() throws -> [HealthRecord] {
        guard (1...20_000_000).contains(size), !deflate.isEmpty, deflate.count <= 21_000_000 else { throw JournalError.invalid }
        var bytes = [UInt8](repeating: 0, count: size + 1)
        let count = deflate.withUnsafeBytes { raw in
            compression_decode_buffer(&bytes, size+1, raw.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, COMPRESSION_ZLIB)
        }
        guard count == size else { throw JournalError.invalid }
        let data = Data(bytes.prefix(size))
        guard Data(SHA256.hash(data: data)).base64EncodedString() == digest else { throw JournalError.invalid }
        let rows = try JSONDecoder().decode([HealthRecord].self, from: data)
        guard (1...512).contains(rows.count) else { throw JournalError.invalid }
        return rows
    }
}

struct HealthTransfer: Codable {
    let sequence: Int64
    let block: HealthBlock
}
