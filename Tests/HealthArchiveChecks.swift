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
        print("PASS — health checkpoints, UUID dedup, rollback, encrypted v10 restore, deletion fences")
    }
}
