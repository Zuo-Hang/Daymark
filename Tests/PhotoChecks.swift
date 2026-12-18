import Foundation

private struct FixtureVision: LocalPhotoProvider {
    func inspect(_ data: Data, event: LifeEvent) async throws -> PhotoOutput {
        guard data == Data([1,2,3]) else { throw JournalError.invalid }
        let lines = ["滴滴出行","订单详情","目的地 首都国际机场","实付 86.50 元"]
        let result = PhotoRules.summarize(lines: lines, labels: ["文档"], caption: event.text, screenshot: true)
        let vector = PhotoVector(version: "mock", bytes: [Float(1), Float(0)].withUnsafeBytes { Data($0) })
        let photo = PhotoInsight(ocr: lines.joined(separator: "\n"), labels: ["文档"], vector: vector,
                                 note: "mock", originalDigest: event.digest!)
        return PhotoOutput(details: photo, insights: result, provider: "FixtureVision v1")
    }
}

extension JournalChecks {
    static func checkPhotos(_ folder: URL, pipeline: Pipeline) async throws {
        let meal = ["餐厅","美食"]
        precondition(PhotoRules.activity(source: .camera, screenshot: false, labels: meal) == "用餐")
        precondition(PhotoRules.activity(source: .photo, screenshot: false, labels: meal, suggestion: "用餐") == nil)
        precondition(PhotoRules.activity(source: .camera, screenshot: true, labels: meal, suggestion: "用餐") == nil)
        precondition(PhotoRules.activity(source: .camera, screenshot: false, labels: ["咖啡"], suggestion: "已喝完") == nil)
        precondition(PhotoRules.activity(source: .camera, screenshot: false, labels: meal + ["厨房","锅具"]) == nil)
        var pipe = pipeline
        pipe.photoProvider = FixtureVision()
        let db = Journal(root: folder.appendingPathComponent("photos-v6"))
        try await db.load()
        let date = Date(timeIntervalSince1970: 1778888444)
        for kind in [CaptureKind.camera, .photo] {
            let id = try await db.add(kind, text: "", date: date, media: Data([1,2,3]), queuePhoto: true)
            let item = await db.events.first { $0.id == id }!
            let job = await db.processing[id]!.job!.id
            let repeatID = try await db.enqueue(item)
            precondition(job == repeatID)
            let (source,next) = try await db.claim()!
            try await pipe.execute(event: source, job: next, journal: db)
        }
        let events = await db.events
        let records = await db.processing
        let index = PhotoIndex(events: events, records: records)
        precondition(index.entries.count == 2 && index.counts.contains { $0.tag == "打车" && $0.count == 2 })
        let (event,analysis) = index.entries[0]
        precondition(analysis.review == .pending && analysis.searchable.contains("首都国际机场"))
        precondition(analysis.insights.summary.contains("86.50") && event.text.isEmpty)
        let vector = analysis.photo!.vector!
        precondition(index.similar(to: event, vector: vector).count == 1)
        precondition(vector.similarity(to: PhotoVector(version: "other", bytes: vector.bytes)) == nil)
        try await db.storeSummary(event: event, base: analysis, response: .init(text:"外部模拟", model:"mock"),
                                  host:"example.invalid", range:0..<0, includedPhoto:true)
        let saved = await db.processing[event.id]!
        precondition(saved.visiblePhoto(for: event) == analysis && saved.latest(for: event)?.inputRange != nil)
        try await db.review(analysis, as: .rejected)
        let rejected = await db.processing[event.id]!
        precondition(rejected.visiblePhoto(for:event) == nil)
        try await db.correctPhoto(rejected.photo(for:event)!, summary:"出行记录", tags:"#出行，出行 AI ai")
        let corrected = await db.processing[event.id]!.visiblePhoto(for:event)!
        precondition(corrected.insights.categories == ["出行","ai"] && corrected.review == .accepted)
        let data = try await db.export()
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        precondition(json["version"] as? Int == 6)
        let restored = Journal(root: folder.appendingPathComponent("restore-v6"))
        try await restored.load()
        let altered = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of:"出行记录",with:"tampered").utf8)
        await rejects { try await restored.restore(altered) }
        try await restored.restore(data)
        let copy = await restored.processing[event.id]!.visiblePhoto(for:event)
        let loadedEvent = await restored.events.first { $0.id == event.id }!
        let bytes = try await restored.original(loadedEvent)
        precondition(bytes == Data([1,2,3]) && copy?.insights == corrected.insights && copy?.photo == analysis.photo)
        try await restored.enqueue(loadedEvent, regenerate: true)
        let (_,job) = try await restored.claim()!
        try await restored.delete([event.id])
        await rejects { try await pipe.execute(event: loadedEvent, job: job, journal: restored) }
        let remaining = await restored.processing
        precondition(remaining[event.id] == nil)
        print("PASS — camera + library pipeline, tags, similar images, review, external isolation, v6, deletion")
    }
}
