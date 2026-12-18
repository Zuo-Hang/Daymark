import Foundation
import Network

extension JournalChecks {
    static func syncChecks(_ temp: URL) async throws {
        let a = Journal(root: temp.appendingPathComponent("a"))
        let root = temp.appendingPathComponent("b")
        let b = Journal(root: root)
        try await a.load()
        try await b.load()
        try await a.saveHealth([healthFixture()], kind: .pulse, anchor: Data([1]))
        let bytes = Data(repeating: 0x81, count: SyncTransport.chunk + 25)
        let id = try await a.add(.photo, text: "test", date: Date(), media: bytes)
        let textID = try await b.add(.text, text: "other", date: Date())
        let text = await b.events.first!
        _ = try await b.enqueue(text)
        let (_, job) = try await b.claim()!
        try await b.publish(job, insights: Insights(summary: "local", categories: [], findings: []),
                            provider: "synthetic", speech: nil)
        let cache = temp.appendingPathComponent("receive")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try bytes.prefix(33).write(to: cache.appendingPathComponent(id.uuidString + ".image"))
        let key = Data(repeating: 42, count: 32)
        let parameters = try SyncTransport.parameters(key)
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters)
        defer { listener.cancel() }
        let queue = DispatchQueue(label: "sync.test")
        listener.newConnectionHandler = { link in
            link.start(queue: queue)
            Task {
                let wire = SyncTransport(connection: link, journal: b, cache: cache, healthEnabled: true)
                defer { link.cancel() }
                _ = try? await wire.exchange(server: true)
            }
        }
        listener.start(queue: queue)
        for _ in 0..<100 where (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(30)) }
        guard let port = listener.port else { throw JournalError.invalid }
        for (round, secret) in [Data(repeating: 41, count: 32),key,key,key].enumerated() {
            let link = NWConnection(host: "::1", port: port, using: try SyncTransport.parameters(secret))
            link.start(queue: queue)
            defer { link.cancel() }
            queue.asyncAfter(deadline: .now()+6) { link.cancel() }
            let wire = SyncTransport(connection: link, journal: a, cache: temp.appendingPathComponent("return"), healthEnabled: round >= 2)
            if secret != key {
                await rejects { _ = try await wire.exchange(server: false) }
                let count = await b.events.count
                precondition(count == 1)
            } else {
                let result = try await wire.exchange(server: false)
                precondition(result == 0)
                let received = try await b.healthInfo()
                precondition(received.count == (round == 1 ? 0 : 1))
            }
        }
        let healthCount = try await b.healthInfo().count
        precondition(healthCount == 1)
        let photo = await b.events.first { $0.id == id }!
        let value = try await b.original(photo)
        let diff = try await b.delta(for: a.syncIndex())
        precondition(value == bytes && diff.isEmpty)
        let analysis = await a.processing[textID]!.history.first!
        try await a.review(analysis, as: .accepted)
        _ = try await b.merge(a.delta(for: b.syncIndex()), from: cache)
        let reviewed = await b.processing[textID]?.history.first?.review
        precondition(reviewed == .accepted)
        try await b.revise(photo, text: "edited", date: photo.occurredAt)
        let update = try await b.delta(for: a.syncIndex())
        // Tampered incoming bytes must not create an event or replace an existing original.
        let empty = Journal(root: temp.appendingPathComponent("empty"))
        try await empty.load()
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data(repeating: 0, count: bytes.count).write(to: cache.appendingPathComponent(photo.filename))
        await rejects { _ = try await empty.merge(update, from: cache) }
        let unchanged = await empty.events
        precondition(unchanged.isEmpty)
        let ok = try await a.merge(update, from: cache)
        let item = await a.events.first { $0.id == id }!
        precondition(ok == 0 && item.text == "edited")
        try await a.revise(item, text: "left", date: item.occurredAt)
        let right = await b.events.first { $0.id == id }!
        try await b.revise(right, text: "right", date: right.occurredAt)
        let conflict = try await a.merge(b.delta(for: a.syncIndex()), from: cache)
        precondition(conflict == 1)
        try await b.delete([id])
        let reopened = Journal(root: root)
        try await reopened.load()
        let ignored = try await a.delta(for: reopened.syncIndex())
        precondition(ignored.isEmpty)
        print("PASS — TLS identity mismatch, bidirectional transfer, resume, deduplication, revisions, conflicts and deletion after restart")
    }
}
