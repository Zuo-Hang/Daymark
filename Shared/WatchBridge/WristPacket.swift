import Foundation
import CryptoKit

// One immutable, bounded file per capture. Hash the exact bytes on both ends.
struct WristPacket: Codable {
    let version: Int
    let id: UUID
    let date: Date
    let zone: String
    let audio: Data?
    let duration: Double
    var title: String { (audio == nil ? "标记当下" : "随手录音") + " · Apple Watch · " + zone }

    init(id: UUID = UUID(), date: Date = Date(), zone: String = TimeZone.current.identifier,
         audio: Data? = nil, duration: Double = 0) {
        version = 1
        self.id = id
        self.date = date
        self.zone = zone
        self.audio = audio
        self.duration = duration
    }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func read(_ url: URL, hash: String) throws -> WristPacket {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...8_000_000).contains(size) else { throw CocoaError(.fileReadCorruptFile) }
        let bytes = try Data(contentsOf: url)
        guard digest(bytes) == hash else { throw CocoaError(.fileReadCorruptFile) }
        let item = try PropertyListDecoder().decode(Self.self, from: bytes)
        guard item.version == 1, item.date.timeIntervalSince1970.isFinite,
              TimeZone(identifier: item.zone) != nil,
              item.audio.map({ !$0.isEmpty && item.duration > 0 && item.duration < 310 }) ?? (item.duration == 0)
        else { throw CocoaError(.fileReadCorruptFile) }
        return item
    }
}

struct WristQueue {
    let root: URL
    init(_ root: URL) throws {
        var folder = root
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        self.root = folder
    }

    func pending() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "packet" }
    }

    func save(_ item: WristPacket) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(item)
        try store(data, id: item.id)
    }

    func store(_ data: Data, id: UUID) throws {
        guard data.count <= 8_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }
        let url = root.appendingPathComponent(id.uuidString + "." + WristPacket.digest(data) + ".packet")
        if FileManager.default.fileExists(atPath: url.path) {
            guard try Data(contentsOf: url) == data else { throw CocoaError(.fileWriteFileExists) }
            return
        }
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func acknowledge(_ id: UUID, hash: String) throws {
        guard hash.count == 64, hash.allSatisfy(\.isHexDigit) else { throw CocoaError(.fileReadCorruptFile) }
        let url = root.appendingPathComponent(id.uuidString + "." + hash + ".packet")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard WristPacket.digest(try Data(contentsOf: url)) == hash else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.removeItem(at: url)
    }
}
