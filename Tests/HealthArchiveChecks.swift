import Foundation

extension JournalChecks {
    static func healthFixture(_ offset: Int = 0) -> HealthRecord {
        let t = 1700000000.125 + Double(offset)
        return HealthRecord(id: UUID(), kind: .pulse, start: t, end: t+1, source: "合成样本", bundle: "test", value: 72)
    }
    static func healthArchiveChecks(_ temp: URL) async throws {
        let root = temp.appendingPathComponent("phone")
        let phone = Journal(root: root)
        try await phone.load()
        let rows = (0..<520).map(healthFixture)
        let anchor = Data([1,2])
        try await phone.saveHealth(rows,kind: .pulse, anchor: anchor)
        try await phone.saveHealth(rows,kind: .pulse, anchor: anchor)
        let reopened = Journal(root: root)
        try await reopened.load()
        let count = try await reopened.healthInfo().count
        let saved = try await reopened.healthAnchor(.pulse)
        precondition(count == rows.count && saved == anchor)
        let invalid = HealthRecord(id: UUID(), kind: .pulse, start: 100, end: 0, source: "test", bundle: "test", value: 72)
        await rejects { try await reopened.saveHealth([healthFixture(),invalid], kind: .pulse, anchor: Data([3])) }
        let unchanged = try await reopened.healthAnchor(.pulse)
        precondition(unchanged == anchor)
        let backup = try await reopened.export()
        if let path = ProcessInfo.processInfo.environment["DAYMARK_HEALTH_FIXTURE"] {
            try backup.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        }
        let plain = try JSONSerialization.jsonObject(with: backup) as! [String:Any]
        precondition(plain["version"] as? Int == 10 && (plain["health"] as? [Any])?.count == 2)
        let target = Journal(root: temp.appendingPathComponent("restore"))
        try await target.load()
        var tampered = plain
        tampered["healthDigest"] = "bad"
        await rejects { try await target.restore(JSONSerialization.data(withJSONObject: tampered)) }
        let encrypted = try BackupCipher.seal(backup,password: "test-fixture-12345")
        try await target.restore(BackupCipher.open(encrypted,password: "test-fixture-12345"))
        let restored = try await target.healthRows(on: DateInterval(start: rows[0].date,duration: 600))
        let localAnchor = try await target.healthAnchor(.pulse)
        precondition(restored == Array(rows.reversed()) && localAnchor == nil)
        await rejects { try await target.restore(backup) }
        try await target.delete([],clearHealth: true)
        try await target.saveHealth(rows,kind: .pulse, anchor: anchor)
        let remaining = try await target.healthInfo().count
        precondition(remaining == 0)
        let route = HealthRecord(id: UUID(), kind: .route, start: 100, end: 110, source: "test", bundle: "test", value: 1,
                                 points: [.init(time: 101, latitude: 31, longitude: 121, altitude: 25, accuracy: 7)])
        try await reopened.saveHealth([route], kind: .route, anchor: anchor)
        _ = try await reopened.add(.text, text: "synthetic", date: rows[0].date)
        let mixed = try await reopened.export()
        let restoredMixed = Journal(root: temp.appendingPathComponent("mixed"))
        try await restoredMixed.load()
        try await restoredMixed.restore(mixed)
        let tracks = try await restoredMixed.healthRows(on: DateInterval(start: route.date, duration: 60))
        let text = await restoredMixed.events.first
        precondition(tracks == [route] && text?.text == "synthetic")
        let replica = Journal(root: temp.appendingPathComponent("replica"))
        try await replica.load()
        let peer = try await reopened.healthSource()
        let first = try await reopened.healthPage(after: 0)!
        try await replica.receiveHealth(first, source: peer)
        let resumed = Journal(root: temp.appendingPathComponent("replica"))
        try await resumed.load()
        let cursor = try await resumed.healthCursor(peer)
        let next = try await reopened.healthPage(after: cursor)!
        try await resumed.receiveHealth(next, source: peer)
        let total = try await resumed.healthInfo().count
        precondition(total == 521)
        print("PASS — health checkpoints, UUID dedup, rollback, encrypted v10 restore, deletion fences")
    }
}
