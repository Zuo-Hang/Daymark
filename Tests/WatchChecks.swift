import Foundation

extension JournalChecks {
    static func watchChecks(_ temp: URL, audio: Data) async throws {
        let folder = temp.appendingPathComponent("offline")
        let queue = try WristQueue(folder)
        let clip = WristPacket(audio: audio, duration: 1)
        try queue.save(clip)
        for _ in 1...9 { try queue.save(WristPacket()) }
        let restarted = try WristQueue(folder)
        let pending = try restarted.pending()
        precondition(pending.count == 10)
        let root = temp.appendingPathComponent("phone")
        let phone = Journal(root: root)
        try await phone.load()
        for url in pending {
            let hash = url.deletingPathExtension().pathExtension
            let item = try WristPacket.read(url, hash: hash)
            await rejects { _ = try WristPacket.read(url, hash: "bad") }
            try restarted.acknowledge(item.id, hash: String(repeating: "0", count: 64))
            precondition(FileManager.default.fileExists(atPath: url.path))
            let first = try await phone.importWrist(item)
            let retry = try await phone.importWrist(item)
            precondition(first && !retry)
            try restarted.acknowledge(item.id, hash: hash)
        }
        let left = try restarted.pending()
        precondition(left.isEmpty)
        let reopened = Journal(root: root)
        try await reopened.load()
        let records = await reopened.events
        precondition(records.count == 10)
        let event = records.first { $0.id == clip.id }!
        try await reopened.revise(event, text: "修订", date: .now)
        let repeated = try await reopened.importWrist(clip)
        precondition(!repeated)
        await rejects { _ = try await reopened.importWrist(WristPacket(id: clip.id)) }
        let backup = try await reopened.export()
        let restored = Journal(root: temp.appendingPathComponent("restored"))
        try await restored.load()
        try await restored.restore(backup)
        let copy = await restored.events.first { $0.id == clip.id }!
        let bytes = try await restored.original(copy)
        precondition(bytes == audio && copy.text == "修订")
        try await reopened.delete([clip.id])
        let afterDelete = Journal(root: root)
        try await afterDelete.load()
        let resurrected = try await afterDelete.importWrist(clip)
        precondition(!resurrected)
        print("Watch offline queue, deduplication, deletion and restore passed")
    }
}
