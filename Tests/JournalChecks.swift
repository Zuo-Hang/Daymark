import Foundation
import AVFoundation

@main struct JournalChecks {
    static func rejects(_ action: () async throws -> Void) async {
        do { try await action(); fatalError("Unexpected success") } catch {}
    }
    static func main() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        healthChecks()
        try await healthArchiveChecks(temp.appendingPathComponent("health"))
        try await samplingChecks(temp.appendingPathComponent("sampling"))
        try await routeChecks(temp.appendingPathComponent("route"))
        try await syncChecks(temp.appendingPathComponent("sync"))
        let root = temp.appendingPathComponent("library")
        let source = Journal(root: root)
        try await source.load()
        let date = Date(timeIntervalSince1970: 1730000000)
        try await source.add(.text, text: "  汤底换了🍲\n", date: date)
        await rejects { try await source.add(.text, text: "  ", date: date) }
        await rejects { try await source.add(.photo, text: "", date: date) }
        try await source.add(.photo, text: "照片", date: date.addingTimeInterval(5), media: Data([1,2,3]))
        try await source.add(.audio, text: "", date: date.addingTimeInterval(10), media: Data([4,5,6]))
        let snapshot = try await source.export()
        let reopened = Journal(root: root)
        try await reopened.load()
        let events = await reopened.events
        precondition(events.map(\.source) == [.audio, .photo, .text])
        precondition(events.last?.text == "  汤底换了🍲\n")
        let backup = try await reopened.export()
        precondition(backup == snapshot)
        await rejects { try await reopened.restore(snapshot) }
        let target = Journal(root: temp.appendingPathComponent("restore"))
        try await target.load()
        let json = String(decoding: snapshot, as: UTF8.self)
        for pair in [("汤底","改动"), ("AQID","AQIE"), ("\u{22}version\u{22}:3","\u{22}version\u{22}:4")] {
            let corrupt = Data(json.replacingOccurrences(of: pair.0, with: pair.1).utf8)
            precondition(corrupt != snapshot)
            await rejects { try await target.restore(corrupt) }
        }
        try await target.restore(snapshot)
        let restored = try await target.export()
        precondition(restored == snapshot)
        let audio = try await target.original(events[0])
        precondition(audio == Data([4,5,6]))
        try await reopened.delete([events[0].id])
        precondition(!fm.fileExists(atPath: root.appendingPathComponent(events[0].filename).path))
        let photo = root.appendingPathComponent(events[1].filename)
        try Data([9]).write(to: photo)
        await rejects { _ = try await reopened.export() }
        try await reopened.delete(Set(events.map(\.id)))
        let files = try fm.contentsOfDirectory(atPath: root.path)
        precondition(files == ["events.sqlite"])
        let legacy = temp.appendingPathComponent("legacy")
        try fm.createDirectory(at: legacy, withIntermediateDirectories: true)
        let legacyURL = legacy.appendingPathComponent("events.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let bytes = try encoder.encode([events[2]])
        let old = #"{"version":1,"pendingDeletion":[],"events":"# + String(decoding: bytes,as: UTF8.self) + "}"
        try Data(old.utf8).write(to: legacyURL)
        let migrated = Journal(root: legacy)
        try await migrated.load()
        let original = await migrated.events
        precondition(original == [events[2]] && !fm.fileExists(atPath: legacyURL.path))
        try await migrated.revise(events[2], text: "修正", date: date)
        await rejects { try await migrated.revise(events[2], text: "过时", date: date) }
        let a = temp.appendingPathComponent("a")
        let b = temp.appendingPathComponent("b")
        try Data([1,2]).write(to: a)
        try Data([3,4]).write(to: b)
        let id = UUID()
        try await migrated.addRecording(id: id, date: date.addingTimeInterval(60), text: Monologue.caption("合成样本"), chunks: [(a,300),(b,3)])
        try await migrated.load()
        let saved = await migrated.events
        precondition(saved[1].history?.first?.text == events[2].text && saved[0].files.count == 2)
        let second = try await migrated.original(saved[0], part: 1)
        precondition(second == Data([3,4]))
        precondition(Monologue.matches(saved[0]) && Monologue.questions.count == 10)
        try await migrated.revise(saved[0], text: "新的标题", date: saved[0].occurredAt)
        let archive = try await migrated.export()
        try await reopened.restore(archive)
        let copy = try await reopened.export()
        precondition(copy == archive)
        let interviews = await reopened.events
        precondition(interviews.filter(Monologue.matches).map(\.id) == [id])
        let reminderCalendar = Calendar(identifier: .gregorian)
        let anchor = reminderCalendar.date(from: DateComponents(year: 2024, month: 2, day: 29, hour: 21))!
        let next = Monologue.nextReminder(from: anchor, months: 12, calendar: reminderCalendar)!
        precondition(next == reminderCalendar.date(from: DateComponents(year: 2025, month: 2, day: 28, hour: 20)))
        let half = Monologue.nextReminder(from: anchor, months: 6, calendar: reminderCalendar)!
        precondition(reminderCalendar.component(.month, from: half) == 8)
        precondition(Monologue.nextReminder(from: anchor, months: 0) == nil)
        print("PASS — monologue history, edited title, archive restore and calendar reminders")
        try await migrated.delete([id])
        for name in saved[0].files { precondition(!fm.fileExists(atPath: legacy.appendingPathComponent(name).path)) }
        let oldArchive = Data(json.replacingOccurrences(of: #""version":3"#, with: #""version":1"#).utf8)
        let v1 = Journal(root: temp.appendingPathComponent("v1"))
        try await v1.load()
        try await v1.restore(oldArchive)
        let v1Events = await v1.events
        precondition(v1Events == events)
        print("PASS — SQLite migration, v1 restore, revision conflicts, multi-part audio")
        let draftBase = temp.appendingPathComponent("drafts")
        let session = AudioDraft(id: UUID(), started: date, occurredAt: date)
        let folder = draftBase.appendingPathComponent(session.id.uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(session).write(to: folder.appendingPathComponent("session.json"))
        let scanned = try AudioDraft.scan(in: draftBase)
        precondition(scanned == [session] && scanned.first?.monologue == nil)
        var interviewDraft = session
        interviewDraft.monologue = true
        try JSONEncoder().encode(interviewDraft).write(to: folder.appendingPathComponent("session.json"))
        let recovered = try AudioDraft.scan(in: draftBase)
        precondition(recovered.first?.monologue == true)
        let sample = folder.appendingPathComponent("sample.wav")
        do {
            let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
            let audio = try AVAudioFile(forWriting: sample, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4410)!
            buffer.frameLength = 4410
            buffer.floatChannelData![0].initialize(repeating: 0, count: 4410)
            try audio.write(from: buffer)
        }
        let usable = AudioDraft.playable([a,sample])
        precondition(usable.count == 1 && usable.first?.0 == sample)
        let orphan = UUID().uuidString + ".m4a"
        try Data([7]).write(to: root.appendingPathComponent(orphan))
        try JSONEncoder().encode([orphan,saved[0].files[0]]).write(to: root.appendingPathComponent("staged.json"))
        try await reopened.load()
        precondition(!fm.fileExists(atPath: root.appendingPathComponent(orphan).path))
        precondition(fm.fileExists(atPath: root.appendingPathComponent(saved[0].files[0]).path))
        let bad = temp.appendingPathComponent("bad")
        try fm.createDirectory(at: bad, withIntermediateDirectories: true)
        let damaged = bad.appendingPathComponent("events.sqlite")
        try Data("bad database".utf8).write(to: damaged)
        await rejects { try await Journal(root: bad).load() }
        let check = try Data(contentsOf: damaged)
        precondition(check == Data("bad database".utf8))
        print("PASS — draft scan, playable audio filtering, interrupted writes and damaged SQLite")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let leap = calendar.date(from: DateComponents(year: 2024, month: 2, day: 29))!
        let daylight = calendar.date(from: DateComponents(year: 2024, month: 3, day: 10))!
        precondition(Period.month.days(containing: leap, calendar: calendar).count == 29)
        precondition(Period.week.days(containing: daylight, calendar: calendar).count == 7)
        precondition(Period.day.days(containing: daylight, calendar: calendar).count == 1)
        let attachments = Journal(root: temp.appendingPathComponent("attachments"))
        try await attachments.load()
        for kind in [CaptureKind.camera,.video,.file] {
            try await attachments.add(kind, text: "合成材料", date: date, media: Data([5,6]), name: "示例.png")
        }
        await rejects { try await attachments.add(.file, text: "", date: date, media: Data([1]), name: "../bad") }
        let plain = try await attachments.export()
        let secret = "synthetic-passphrase-测试"
        let protected = try BackupCipher.seal(plain, password: secret)
        let another = try BackupCipher.seal(plain, password: secret)
        precondition(protected != another && !String(decoding: protected, as: UTF8.self).contains("合成材料"))
        await rejects { _ = try BackupCipher.open(protected, password: "wrong-password") }
        await rejects { _ = try BackupCipher.seal(plain, password: "abc") }
        var broken = try JSONSerialization.jsonObject(with: protected) as! [String: String]
        var ciphertext = Data(base64Encoded: broken["combined"]!)!
        ciphertext[24] ^= 1
        broken["combined"] = ciphertext.base64EncodedString()
        let tampered = try JSONSerialization.data(withJSONObject: broken)
        await rejects { _ = try BackupCipher.open(tampered, password: secret) }
        let decoded = try BackupCipher.open(protected, password: secret)
        precondition(decoded == plain)
        let before = await attachments.events
        try await attachments.delete(Set(before.map(\.id)))
        try await attachments.restore(decoded)
        let again = try await attachments.export()
        precondition(again == plain)
        let v2JSON = json.replacingOccurrences(of: #""version":3"#, with: #""version":2"#)
        let v2 = Journal(root: temp.appendingPathComponent("v2"))
        try await v2.load()
        try await v2.restore(Data(v2JSON.utf8))
        let v2rows = await v2.events
        precondition(v2rows == events)
        print("PASS — calendar boundaries, v2 restore, attachments, encrypted round-trip, wrong password and tampering")
        let url = root.appendingPathComponent("events.json")
        try Data("damaged".utf8).write(to: url)
        await rejects { try await reopened.load() }
        await rejects { try await reopened.add(.text, text: "x", date: date) }
        let untouched = try Data(contentsOf: url)
        precondition(untouched == Data("damaged".utf8))
        try await checkProcessing(temp)
        try await checkLife(temp)
        print("PASS — capture, validation, restart, archive, integrity, deletion, corruption protection")
    }
}
