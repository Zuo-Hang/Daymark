import Foundation
import CryptoKit

enum CaptureKind: String, Codable, CaseIterable {
    case text, photo, audio, camera, video, file
    var title: String {
        switch self { case .text: "文字"; case .photo: "照片"; case .audio: "录音"; case .camera: "拍照"; case .video: "视频"; case .file: "文件" }
    }
    var icon: String {
        switch self { case .text: "square.and.pencil"; case .photo: "photo"; case .audio: "waveform"; case .camera: "camera"; case .video: "video"; case .file: "doc" }
    }
}

struct Revision: Codable, Equatable {
    let text: String
    let occurredAt: Date
    let replacedAt: Date
}
enum RecordingTrack: String, Codable, CaseIterable {
    // Sorted draft names keep the playable mix first, including after recovery.
    case mix = "0-mix", system = "1-system", microphone = "2-mic"
    var title: String {
        switch self { case .mix: "混合"; case .system: "内部声音"; case .microphone: "麦克风" }
    }
}

struct AudioPart: Codable, Equatable {
    let id: UUID
    let bytes: Int
    let digest: String
    let duration: Double
    var track: RecordingTrack?
    var name: String { id.uuidString + ".m4a" }
}

struct LifeEvent: Codable, Identifiable, Equatable {
    let id: UUID
    let createdAt: Date
    var occurredAt: Date
    let source: CaptureKind
    var text: String
    let digest: String?
    let bytes: Int
    var schemaVersion: Int
    let processingStatus: String
    var history: [Revision]?
    var parts: [AudioPart]?
    var files: [String] { parts?.map(\.name) ?? (source == .text ? [] : [filename]) }
    var hasTracks: Bool { parts?.first?.track != nil }
    var transcriptionCount: Int { hasTracks ? 1 : files.count }
    var attachmentName: String?
    var life: LifeDetails?
    var routePoint: RoutePoint?
    var filename: String {
        switch source {
        case .audio: id.uuidString + ".m4a"
        case .video: id.uuidString + ".mov"
        case .file: id.uuidString + ".bin"
        default: id.uuidString + ".image"
        }
    }
    static func isAsset(_ name: String, id: UUID) -> Bool {
        [".image",".m4a",".mov",".bin"].contains { name == id.uuidString + $0 }
    }
}

enum JournalError: LocalizedError {
    case invalid, occupied, missing, cleanup
    var errorDescription: String? {
        switch self {
        case .invalid: "数据格式、版本或校验值异常，已停止操作。"
        case .occupied: "为保护已有记录，只能恢复到空资料库。"
        case .missing: "原件缺失或损坏，请检查备份。"
        case .cleanup: "记录已移除，残留文件待清理。请重新打开应用重试。"
        }
    }
}

private struct Index: Codable {
    let version: Int
    let events: [LifeEvent]
    let pendingDeletion: [String]
}
private struct Archive: Codable {
    let version: Int
    let events: [LifeEvent]
    let media: [String: Data]
    let sha256: String
    var analyses: [ProcessingRecord]?
    var analysisDigest: String?
    var health: [HealthBlock]?
    var healthDigest: String?
}
private func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

actor Journal {
    private let root: URL
    private let fm = FileManager.default
    private var index: URL { root.appendingPathComponent("events.json") }
    private(set) var events: [LifeEvent] = []
    private(set) var processing: [UUID: ProcessingRecord] = [:]
    private var pending: [String] = []
    private var database: EventDatabase?
    private var loaded = false

    init(root: URL) { self.root = root }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }
    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
    private func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
    private func validate(_ items: [LifeEvent]) throws {
        guard Set(items.map(\.id)).count == items.count else { throw JournalError.invalid }
        try Inventory.check(items)
        guard Set(items.flatMap(\.files)).count == items.flatMap(\.files).count else { throw JournalError.invalid }
        for item in items {
            if let parts = item.parts {
                let tracks = parts.compactMap(\.track)
                guard tracks.isEmpty || (tracks.count == parts.count &&
                      tracks == RecordingTrack.allCases.filter(tracks.contains)),
                      item.source == .audio, item.schemaVersion == 2, !parts.isEmpty,
                      parts.allSatisfy({ $0.duration > 0 && $0.bytes > 0 && $0.bytes < 100_000_000 && $0.digest.count == 64 }),
                      parts.reduce(0, { $0 + $1.bytes }) == item.bytes,
                      item.digest == hash(try encode(parts)) else { throw JournalError.invalid }
            }
            if let name = item.attachmentName {
                guard name != ".", name != "..", !name.isEmpty, !name.contains("/"), !name.contains("\\"),
                      !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                else { throw JournalError.invalid }
            }
            if let point = item.routePoint {
                guard item.schemaVersion == (point.sample == nil ? 5 : 6), point.valid, point.id == item.id,
                      point.timestamp == item.occurredAt, item.source == .text,
                      item.life == nil, item.history == nil, item.text == "位置打点" else { throw JournalError.invalid }
            } else if item.schemaVersion >= 5 { throw JournalError.invalid }
            guard [1,2,3,4,5,6].contains(item.schemaVersion), item.processingStatus == "notRequired",
                  item.source == .text
                  ? (!item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && item.digest == nil && item.bytes == 0)
                  : (item.digest?.count == 64 && item.bytes > 0)
            else { throw JournalError.invalid }
        }
    }
    func load() throws {
        loaded = false
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        #if os(iOS)
        var location = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try location.setResourceValues(values)
        #endif
        let url = root.appendingPathComponent("events.sqlite")
        let legacy = fm.fileExists(atPath: index.path)
        let existing = fm.fileExists(atPath: url.path)
        if !legacy, !existing, !(try fm.contentsOfDirectory(atPath: root.path)).isEmpty {
            throw JournalError.missing
        }
        #if os(iOS)
        try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: root.path)
        #endif
        let db = try EventDatabase(url)
        database = db
        if let stored = try db.read() {
            let rows = try stored.rows.map { try decode(LifeEvent.self, $0) }
            try validate(rows)
            events = rows
            pending = try decode([String].self, stored.pending)
        } else {
            if existing && !legacy { throw JournalError.invalid }
            let old = legacy ? try decode(Index.self, Data(contentsOf: index)) : Index(version: 1, events: [], pendingDeletion: [])
            guard old.version == 1 else { throw JournalError.invalid }
            try validate(old.events)
            events = []
            try commit(old.events, removing: old.pendingDeletion)
        }
        if legacy {
            let old = try decode(Index.self, Data(contentsOf: index))
            guard old.version == 1, old.events == events, old.pendingDeletion == pending,
                  let verified = try db.read(), try verified.rows.map({ try decode(LifeEvent.self,$0) }) == events
            else { throw JournalError.invalid }
            try fm.removeItem(at: index)
        }
        let rows = try db.derivedRows().map { try decode(ProcessingRecord.self, $0) }
        processing = try checked(rows, for: events)
        for (id, var record) in processing where record.job?.state == .running {
            record.job?.state = .queued
            try saveProcessing(record, id: id)
        }
        try cleanup()
        try reconcileFiles()
        loaded = true
    }
    // Only uncommitted files from our own write-ahead list are safe to clean up.
    private var staging: URL { root.appendingPathComponent("staged.json") }
    private func stage(_ names: [String]) throws {
        try reconcileFiles()
        guard !names.isEmpty else { return }
        for name in names where fm.fileExists(atPath: root.appendingPathComponent(name).path) {
            throw JournalError.occupied
        }
        try write(encode(names), to: staging)
    }
    private func reconcileFiles() throws {
        guard fm.fileExists(atPath: staging.path) else { return }
        let names = try decode([String].self, Data(contentsOf: staging))
        let referenced = Set(events.flatMap(\.files))
        for name in names where !referenced.contains(name) {
            guard let id = UUID(uuidString: String(name.prefix(36))),
                  LifeEvent.isAsset(name, id: id) else { throw JournalError.invalid }
            let url = root.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        }
        try fm.removeItem(at: staging)
    }
    private func checked(_ rows: [ProcessingRecord], for items: [LifeEvent]) throws -> [UUID: ProcessingRecord] {
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id,$0) })
        var result: [UUID: ProcessingRecord] = [:]
        for row in rows {
            guard result[row.id] == nil, let event = byID[row.id] else { throw JournalError.invalid }
            try row.validate(for: event)
            result[row.id] = row
        }
        return result
    }
    private func commit(_ items: [LifeEvent], removing names: [String], restored: [UUID: ProcessingRecord]? = nil, health: [HealthBlock]? = nil, clearHealth: Bool = false) throws {
        guard let database else { throw JournalError.invalid }
        let sorted = items.sorted { $0.occurredAt > $1.occurredAt }
        let old = Dictionary(uniqueKeysWithValues: events.map { ($0.id,$0) })
        let changes = try sorted.filter { old[$0.id] != $0 }.map { ($0,try encode($0)) }
        let removed = Set(old.keys).subtracting(items.map(\.id))
        var next = restored ?? processing
        for id in removed { next[id] = nil }
        for (item,_) in changes where old[item.id] != nil { next[item.id]?.job = nil }
        let updates = next.filter { processing[$0.key] != $0.value }
        try database.apply(changes, removed: removed, pending: encode(names), derived: updates.mapValues { try encode($0) }, health: health, clearHealth: clearHealth)
        processing = next
        events = sorted
        pending = names
    }
    private func cleanup() throws {
        guard !pending.isEmpty else { return }
        for name in pending {
            guard let id = UUID(uuidString: String(name.prefix(36))),
                  LifeEvent.isAsset(name, id: id),
                  !events.flatMap(\.files).contains(name) else { throw JournalError.invalid }
            let url = root.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        }
        try commit(events, removing: [])
    }
    @discardableResult
    func add(_ kind: CaptureKind, text: String, date: Date, media: Data? = nil, name: String? = nil, queuePhoto: Bool = false) throws -> UUID {
        guard loaded, (kind == .text) == (media == nil) else { throw JournalError.invalid }
        let item = LifeEvent(id: UUID(), createdAt: Date(), occurredAt: date, source: kind,
                             text: text, digest: media.map(hash), bytes: media?.count ?? 0,
                             schemaVersion: [.video,.file,.camera].contains(kind) ? 3 : 1, processingStatus: "notRequired", attachmentName: name)
        try validate([item])
        let url = root.appendingPathComponent(item.filename)
        try stage(item.files)
        defer { try? reconcileFiles() }
        if let media { try write(media, to: url) }
        do {
            var next = processing
            if item.isPhoto && queuePhoto {
                let job = ProcessingJob(id: UUID(), eventID: item.id, revision: item.revision,
                                        created: Date(), automatic: true, language: "zh-CN")
                next[item.id] = ProcessingRecord(id: item.id, job: job)
            }
            try commit(events + [item], removing: [], restored: next)
        }
        catch {
            if media != nil { try? fm.removeItem(at: url) }
            throw error
        }
        return item.id
    }
    func revise(_ original: LifeEvent, text: String, date: Date) throws {
        guard loaded, !original.isStructured, let i = events.firstIndex(of: original) else { throw JournalError.invalid }
        if original.text == text && original.occurredAt == date { return }
        var copy = events
        copy[i].history = (original.history ?? []) + [Revision(text: original.text, occurredAt: original.occurredAt, replacedAt: Date())]
        copy[i].text = text
        copy[i].occurredAt = date
        copy[i].schemaVersion = max(2, original.schemaVersion)
        try validate([copy[i]])
        try commit(copy, removing: [])
    }
    func addRecording(id: UUID, date: Date, text: String, chunks: [(URL, Double)]) throws {
        guard loaded, !chunks.isEmpty else { throw JournalError.invalid }
        guard !events.contains(where: { $0.id == id }) else { throw JournalError.occupied }
        let ids = chunks.map { _ in UUID() }
        try stage(ids.map { $0.uuidString + ".m4a" })
        defer { try? reconcileFiles() }
        var parts: [AudioPart] = []
        do {
            for (url,duration) in chunks {
                let data = try Data(contentsOf: url)
                let part = AudioPart(id: ids[parts.count], bytes: data.count, digest: hash(data), duration: duration,
                                     track: RecordingTrack(rawValue: url.deletingPathExtension().lastPathComponent))
                try write(data, to: root.appendingPathComponent(part.name))
                parts.append(part)
            }
            let item = LifeEvent(id: id, createdAt: Date(), occurredAt: date, source: .audio,
                text: text, digest: hash(try encode(parts)), bytes: parts.reduce(0) { $0 + $1.bytes },
                schemaVersion: 2, processingStatus: "notRequired", parts: parts)
            try validate([item])
            try commit(events + [item], removing: [])
        } catch {
            for part in parts { try? fm.removeItem(at: root.appendingPathComponent(part.name)) }
            throw error
        }
    }
    func original(_ event: LifeEvent, part: Int = 0) throws -> Data {
        guard loaded, events.contains(event), event.source != .text else { throw JournalError.missing }
        if let parts = event.parts {
            guard parts.indices.contains(part) else { throw JournalError.invalid }
            let segment = parts[part]
            let data = try Data(contentsOf: root.appendingPathComponent(segment.name))
            guard hash(data) == segment.digest, data.count == segment.bytes else { throw JournalError.missing }
            return data
        }
        let data = try Data(contentsOf: root.appendingPathComponent(event.filename))
        guard hash(data) == event.digest, data.count == event.bytes else { throw JournalError.missing }
        return data
    }
    #if os(macOS)
    func verifiedAudioURL(_ item: LifeEvent, part: Int) throws -> URL {
        guard item.source == .audio, item.files.indices.contains(part) else { throw JournalError.invalid }
        _ = try original(item, part: part)
        return root.appendingPathComponent(item.files[part])
    }
    #endif
    func videoURL(_ item: LifeEvent) throws -> URL {
        guard item.source == .video else { throw JournalError.invalid }
        guard loaded, events.contains(item) else { throw JournalError.missing }
        return root.appendingPathComponent(item.filename)
    }
    func delete(_ ids: Set<UUID>, clearHealth: Bool = false) throws {
        guard loaded else { throw JournalError.invalid }
        let names = events.filter { ids.contains($0.id) && $0.source != .text }.flatMap(\.files)
        var kept = events.filter { !ids.contains($0.id) }
        for i in kept.indices {
            guard var detail = kept[i].life, detail.references.contains(where: ids.contains) else { continue }
            detail.related.removeAll { ids.contains($0) }
            if let recipe = detail.recipe, let parent = recipe.parent, ids.contains(parent) {
                detail.recipe = RecipeVersion(family: recipe.family, version: recipe.version, parent: nil)
            }
            if let old = detail.session {
                detail.session = CookingSession(recipeID: old.recipeID.flatMap { ids.contains($0) ? nil : $0 },
                    timer: old.timer, ended: old.ended, used: old.used.filter { !ids.contains($0.id) })
            }
            kept[i].life = detail
        }
        try Inventory.check(kept)
        try commit(kept, removing: names, clearHealth: clearHealth)
        do { try cleanup() } catch { loaded = false; throw JournalError.cleanup }
    }
    func export() throws -> Data {
        guard loaded else { throw JournalError.invalid }
        var media: [String: Data] = [:]
        for item in events where item.source != .text {
            for (i,name) in item.files.enumerated() { media[name] = try original(item, part: i) }
        }
        let results = processing.values.filter { !$0.history.isEmpty }.map {
            ProcessingRecord(id: $0.id, history: $0.history)
        }.sorted { $0.id.uuidString < $1.id.uuidString }
        var blocks: [HealthBlock] = []
        var cursor: Int64 = 0
        while let page = try healthPage(after: cursor) {
            blocks.append(page.block)
            cursor = page.sequence
        }
        if !blocks.isEmpty {
            return try encode(Archive(version: 10, events: events, media: media, sha256: hash(encode(events)),
                                      analyses: results, analysisDigest: hash(encode(results)),
                                      health: blocks, healthDigest: hash(encode(blocks))))
        }
        let hasLife = events.contains { $0.life != nil }
        let hasTracks = events.contains { $0.hasTracks }
        let hasRoute = events.contains { $0.routePoint != nil }
        guard !results.isEmpty || hasLife || hasTracks || hasRoute else {
            return try encode(Archive(version: 3, events: events, media: media, sha256: hash(encode(events))))
        }
        let hasPhotos = results.contains { $0.history.contains { $0.photo != nil } }
        return try encode(Archive(version: events.contains(where: { $0.routePoint?.sample != nil }) ? 9 : hasRoute ? 8 : hasTracks ? 7 : hasPhotos ? 6 : (hasLife ? 5 : 4), events: events, media: media, sha256: hash(encode(events)),
                                  analyses: results, analysisDigest: hash(encode(results))))
    }
    func restore(_ data: Data) throws {
        guard loaded, events.isEmpty, try healthInfo().count == 0 else { throw JournalError.occupied }
        let archive = try decode(Archive.self, data)
        if archive.version == 10 {
            guard let health = archive.health, !health.isEmpty,
                  archive.healthDigest == hash(try encode(health)) else { throw JournalError.invalid }
        } else if archive.health != nil || archive.healthDigest != nil { throw JournalError.invalid }
        try validate(archive.events)
        let assets = archive.events.filter { $0.source != .text }
        let results = archive.analyses ?? []
        if [4,5,6,7,8,9,10].contains(archive.version) {
            guard archive.analyses != nil, archive.analysisDigest == hash(try encode(results)),
                  results.allSatisfy({ $0.job == nil }) else { throw JournalError.invalid }
        } else if archive.analyses != nil || archive.analysisDigest != nil { throw JournalError.invalid }
        let imported = try checked(results, for: archive.events)
        guard archive.version >= 9 || archive.events.allSatisfy({ $0.routePoint?.sample == nil }),
              archive.version >= 8 || archive.events.allSatisfy({ $0.routePoint == nil }),
              archive.version >= 7 || !assets.contains(where: { $0.hasTracks }),
              archive.version >= 6 || !results.contains(where: { $0.history.contains { $0.photo != nil } }),
              (1...10).contains(archive.version), archive.version >= 5 || archive.events.allSatisfy({ $0.life == nil }), hash(try encode(archive.events)) == archive.sha256,
              assets.flatMap(\.files).count == archive.media.count else { throw JournalError.invalid }
        for item in assets {
            for (i,name) in item.files.enumerated() {
                guard let bytes = archive.media[name], bytes.count == (item.parts?[i].bytes ?? item.bytes),
                      hash(bytes) == (item.parts?[i].digest ?? item.digest) else { throw JournalError.invalid }
            }
        }
        try stage(assets.flatMap(\.files))
        defer { try? reconcileFiles() }
        var written: [URL] = []
        do {
            for name in assets.flatMap(\.files) {
                let url = root.appendingPathComponent(name)
                guard !fm.fileExists(atPath: url.path), let bytes = archive.media[name] else {
                    throw JournalError.invalid
                }
                try write(bytes, to: url)
                written.append(url)
            }
            try commit(archive.events, removing: [], restored: imported, health: archive.health)
        } catch {
            for url in written { try? fm.removeItem(at: url) }
            throw error
        }
    }
}

extension Journal {
    private func saveProcessing(_ record: ProcessingRecord?, id: UUID) throws {
        guard let database, let event = events.first(where: { $0.id == id }) else { throw AnalysisFailure.stale }
        try record?.validate(for: event)
        let update = try record.map { [id: try encode($0)] } ?? [:]
        try database.apply([], removed: [], pending: encode(pending), derived: update, purged: record == nil ? [id] : [])
        processing[id] = record
    }

    @discardableResult
    func enqueue(_ event: LifeEvent, language: String = "zh-CN",
                 automatic: Bool = false, regenerate: Bool = false) throws -> UUID {
        guard loaded, events.contains(event), event.canAnalyze else { throw AnalysisFailure.stale }
        var record = processing[event.id] ?? ProcessingRecord(id: event.id)
        if let job = record.job, [.queued,.running].contains(job.state) { return job.id }
        if !regenerate, let latest = record.latest(for: event), record.job == nil { return latest.id }
        var job = ProcessingJob(id: UUID(), eventID: event.id, revision: event.revision, created: Date(),
                                automatic: automatic, language: language)
        if let old = record.job, old.revision == event.revision, old.language == language,
           old.state == .failed { job.segments = old.segments }
        record.job = job
        try saveProcessing(record, id: event.id)
        return job.id
    }
    func claim() throws -> (LifeEvent, ProcessingJob)? {
        guard loaded,
              let next = processing.values.compactMap(\.job).filter({ $0.state == .queued }).min(by: { $0.created < $1.created }),
              var record = processing[next.eventID], let item = events.first(where: { $0.id == next.eventID })
        else { return nil }
        var job = next
        job.state = .running
        record.job = job
        try saveProcessing(record, id: next.eventID)
        return (item,job)
    }
    private func live(_ job: ProcessingJob) throws -> ProcessingRecord {
        guard loaded, let record = processing[job.eventID], record.job?.id == job.id,
              record.job?.state == .running,
              events.contains(where: { $0.id == job.eventID && $0.revision == job.revision })
        else { throw AnalysisFailure.stale }
        return record
    }
    func audioInput(_ event: LifeEvent, job: ProcessingJob, part: Int) throws -> URL {
        _ = try live(job)
        guard event.id == job.eventID, event.source == .audio, event.files.indices.contains(part) else { throw JournalError.invalid }
        _ = try original(event, part: part)
        return root.appendingPathComponent(event.files[part])
    }
    func checkpoint(_ job: ProcessingJob, part: TranscriptPart) throws {
        var record = try live(job)
        guard record.job?.segments.count == part.id else { throw JournalError.invalid }
        record.job?.segments.append(part)
        try saveProcessing(record, id: job.eventID)
    }
    func publish(_ job: ProcessingJob, insights: Insights, provider: String, speech: String?, photo: PhotoInsight? = nil) throws {
        try Task.checkCancellation()
        var record = try live(job)
        let output = Analysis(id: job.id, eventID: job.eventID, revision: job.revision, created: Date(),
                              provider: provider, speech: speech, segments: record.job?.segments ?? [],
                              insights: insights, previous: record.history.last?.id, photo: photo)
        record.history.append(output)
        record.job = nil
        try saveProcessing(record, id: record.id)
    }
    func endJob(_ job: ProcessingJob, state: JobState, issue: String? = nil) throws {
        guard loaded, var record = processing[job.eventID], record.job?.id == job.id,
              let old = record.job?.state, old == .running || old == .queued else { return }
        record.job?.state = state
        record.job?.issue = issue
        if state == .cancelled { record.job?.segments = [] }
        try saveProcessing(record, id: record.id)
    }
    func review(_ value: Analysis, as decision: Review) throws {
        guard loaded, var record = processing[value.eventID],
              let index = record.history.firstIndex(of: value),
              record.history.last == value || (value.inputRange != nil && record.history.last(where: { $0.inputRange != nil }) == value) || (value.photo != nil && record.history.last(where: { $0.photo != nil }) == value),
              events.contains(where: { $0.id == value.eventID && $0.revision == value.revision })
        else { throw AnalysisFailure.stale }
        record.history[index].review = decision
        try saveProcessing(record, id: record.id)
    }
    func correctPhoto(_ value: Analysis, summary: String, tags: String) throws {
        let detail = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard loaded, let photo = value.photo, !detail.isEmpty, detail.count <= 2000,
              var record = processing[value.eventID], record.job == nil,
              let event = events.first(where: { $0.id == value.eventID }),
              record.photo(for: event) == value else { throw AnalysisFailure.stale }
        let insights = Insights(summary: detail, categories: PhotoRules.tags([tags]), findings: [])
        record.history.append(Analysis(id: UUID(), eventID: event.id, revision: event.revision, created: Date(),
            provider: "手动修订 · " + String(value.provider.replacingOccurrences(of: "手动修订 · ", with: "").prefix(300)),
            speech: nil, segments: [], insights: insights, previous: value.id, review: .accepted, photo: photo))
        try saveProcessing(record, id: event.id)
    }
    func correct(_ value: Analysis, segment: Int, text: String) async throws {
        guard value.segments.indices.contains(segment), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let event = events.first(where: { $0.id == value.eventID && $0.revision == value.revision })
        else { throw AnalysisFailure.stale }
        var parts = value.segments
        parts[segment] = TranscriptPart(id: segment, text: text, duration: parts[segment].duration)
        let provider = ExtractiveProvider()
        let result = try await provider.analyze(([event.text] + parts.map(\.text)).joined(separator: "\n"))
        guard loaded, events.contains(event), var record = processing[value.eventID],
              record.history.last == value, record.job == nil else { throw AnalysisFailure.stale }
        record.history.append(Analysis(id: UUID(), eventID: event.id, revision: event.revision, created: Date(),
            provider: provider.identifier, speech: "人工校正", segments: parts, insights: result, previous: value.id))
        try saveProcessing(record, id: event.id)
    }
    func clearProcessing(_ event: LifeEvent) throws {
        guard loaded, events.contains(event) else { throw AnalysisFailure.stale }
        try saveProcessing(nil, id: event.id)
    }
}

extension Journal {
    func storeSummary(event: LifeEvent, base: Analysis?, response: ChatResult,
                      host: String, range: Range<Int>, includedPhoto: Bool = false,
                      photoDraft: String? = nil) async throws {
        let full = [event.text,base?.transcript ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
        guard range.lowerBound >= 0, range.upperBound <= full.count,
              !includedPhoto || event.isPhoto, !range.isEmpty || (includedPhoto && full.isEmpty) else { throw JournalError.invalid }
        let input = String(full.dropFirst(range.lowerBound).prefix(range.count))
        let extracted: Insights
        if includedPhoto && input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            extracted = Insights(summary: response.text, categories: [], findings: [])
        } else { extracted = try await ExtractiveProvider().analyze(input) }
        var scope = range.isEmpty ? "" : "原文与转录拼接后第 \(range.lowerBound + 1)–\(range.upperBound) 字"
        if includedPhoto { scope = "照片副本" + (scope.isEmpty ? "" : " · " + scope) }
        try Task.checkCancellation()
        guard loaded, events.contains(event), processing[event.id]?.latest(for: event) == base,
              processing[event.id]?.job == nil || (event.isPhoto && processing[event.id]?.hasActiveJob == false)
        else { throw AnalysisFailure.stale }
        var record = processing[event.id] ?? ProcessingRecord(id: event.id)
        let summary = Insights(summary: response.text, categories: extracted.categories, findings: extracted.findings)
        let version = photoDraft != nil ? " · 场景提示 v2" : (includedPhoto ? " · 图文提示 v1" : " · 提示 v1")
        let result = Analysis(id: UUID(), eventID: event.id, revision: event.revision, created: Date(),
            provider: host + " · " + response.model + version, speech: base?.speech,
            segments: base?.segments ?? [], insights: summary, previous: base?.id,
            inputRange: scope)
        record.history.append(result)
        if let photoDraft {
            guard includedPhoto else { throw JournalError.invalid }
            if photoDraft != response.text {
                record.history.append(try revisedSummary(result, text: photoDraft))
            }
        }
        try saveProcessing(record, id: event.id)
    }

    private func revisedSummary(_ value: Analysis, text: String) throws -> Analysis {
        let summary = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty, summary.count <= 24000, value.inputRange != nil, value.photo == nil else {
            throw JournalError.invalid
        }
        let insights = Insights(summary: summary, categories: value.insights.categories, findings: value.insights.findings)
        return Analysis(id: UUID(), eventID: value.eventID, revision: value.revision, created: Date(),
            provider: "手动修订 · " + value.provider.replacingOccurrences(of: "手动修订 · ", with: ""),
            speech: value.speech, segments: value.segments, insights: insights, previous: value.id,
            review: .accepted, inputRange: value.inputRange)
    }

    func revisePhotoSummary(event: LifeEvent, base: Analysis, text: String) throws {
        guard loaded, event.isPhoto, events.contains(event), var record = processing[event.id],
              !record.hasActiveJob, record.history.last(where: { $0.inputRange != nil && $0.revision == event.revision }) == base
        else { throw AnalysisFailure.stale }
        record.history.append(try revisedSummary(base, text: text))
        try saveProcessing(record, id: event.id)
    }
}

extension Journal {
    func appendLife(_ entries: [LifeEvent]) throws {
        guard loaded, !entries.isEmpty, entries.allSatisfy({ $0.life != nil && $0.source == .text }) else { throw LifeError.invalid }
        let next = events + entries
        guard Set(next.map(\.id)).count == next.count else { throw LifeError.duplicate }
        try validate(next)
        try commit(next, removing: [])
    }
    func setTimer(_ id: UUID, timer: KitchenTimer?) throws {
        guard loaded, let i = events.firstIndex(where: { $0.id == id && $0.isCooking }) else { throw LifeError.stale }
        var next = events
        next[i].life?.session?.timer = timer
        try commit(next, removing: [])
    }
    func finishCooking(_ id: UUID, at date: Date, uses: [Usage], notes: String,
                       rating: Int?, related: [UUID]) throws {
        guard loaded, let i = events.firstIndex(where: { $0.id == id && $0.isCooking }) else { throw LifeError.stale }
        var next = events
        let prior = next[i]
        next[i].history = [Revision(text: prior.text, occurredAt: prior.occurredAt, replacedAt: date)]
        next[i].text = [prior.life?.label ?? "烹饪",notes].filter { !$0.isEmpty }.joined(separator: "\n")
        next[i].life?.session?.ended = date
        next[i].life?.session?.timer = nil
        next[i].life?.session?.used = uses
        next[i].life?.rating = rating
        next[i].life?.related = related
        try validate(next)
        try commit(next, removing: [])
    }
}

// A peer receives saved content only. Jobs, credentials and drafts are device-local.
struct SyncEntry: Codable {
    let event: LifeEvent
    let analyses: [Analysis]
}

struct SyncIndex: Codable {
    let version: Int
    let hashes: [UUID: String]
    let blocked: Set<UUID>
    var acceptsRoutes: Bool?
    var acceptsSamples: Bool?
    var acceptsHealthV1: Bool?
    var healthSource: UUID?
}

extension Journal {
    private func share(_ event: LifeEvent) -> SyncEntry {
        SyncEntry(event: event, analyses: processing[event.id]?.history ?? [])
    }

    func syncIndex() throws -> SyncIndex {
        guard loaded, let database else { throw JournalError.invalid }
        let blocked = try database.syncBlocks()
        var hashes = [UUID: String]()
        for event in events where !blocked.contains(event.id) {
            hashes[event.id] = hash(try encode(share(event)))
        }
        return SyncIndex(version: 1, hashes: hashes, blocked: blocked, acceptsRoutes: true, acceptsSamples: true)
    }

    func delta(for peer: SyncIndex) throws -> [SyncEntry] {
        guard peer.version == 1 else { throw JournalError.invalid }
        let local = try syncIndex()
        return events.compactMap {
            guard ($0.routePoint?.sample == nil || peer.acceptsSamples == true),
                  ($0.routePoint == nil || peer.acceptsRoutes == true), !peer.blocked.contains($0.id), let digest = local.hashes[$0.id],
                  digest != peer.hashes[$0.id] else { return nil }
            return share($0)
        }
    }

    // Compare at archive precision, including when this process just created a subsecond timestamp.
    private func extends(_ newer: SyncEntry, _ older: SyncEntry) throws -> Bool {
        let a = newer.event, b = older.event
        guard newer.analyses.count >= older.analyses.count else { return false }
        for (new, old) in zip(newer.analyses, older.analyses) {
            var prior = new
            if old.review == .pending { prior.review = .pending }
            guard try encode(prior) == encode(old) else { return false }
        }
        if try encode(a) == encode(b) { return true }
        guard a.revision > b.revision, let history = a.history else { return false }
        var prior = a
        let previous = history[b.revision - 1]
        prior.occurredAt = previous.occurredAt
        prior.text = previous.text
        prior.schemaVersion = b.schemaVersion
        prior.history = b.history == nil ? nil : Array(history.prefix(b.revision - 1))
        return try encode(prior) == encode(b)
    }

    func syncSource(_ event: LifeEvent, part: Int) throws -> URL {
        guard loaded, events.contains(event), event.files.indices.contains(part) else { throw JournalError.missing }
        return root.appendingPathComponent(event.files[part])
    }

    func merge(_ rows: [SyncEntry], from folder: URL) throws -> Int {
        guard loaded, let database, Set(rows.map { $0.event.id }).count == rows.count else { throw JournalError.invalid }
        let blocked = try database.syncBlocks()
        var next = Dictionary(uniqueKeysWithValues: events.map { ($0.id, $0) })
        var analyses = processing
        var additions = [LifeEvent]()
        var conflicts = 0
        var changed = false
        for row in rows {
            let item = row.event
            guard !blocked.contains(item.id) else { continue }
            if let old = next[item.id] {
                let local = share(old)
                if try extends(local, row) { continue }
                guard processing[item.id]?.hasActiveJob != true, try extends(row, local) else {
                    conflicts += 1
                    continue
                }
            } else { additions.append(item) }
            if !row.analyses.isEmpty {
                let record = ProcessingRecord(id: item.id, history: row.analyses)
                try record.validate(for: item)
                analyses[item.id] = record
            }
            next[item.id] = item
            changed = true
        }
        guard changed else { return conflicts }
        let items = Array(next.values)
        try validate(items)
        try Task.checkCancellation()
        try stage(additions.flatMap(\.files))
        defer { try? reconcileFiles() }
        for item in additions {
            for (i,name) in item.files.enumerated() {
                try Task.checkCancellation()
                let bytes = try Data(contentsOf: folder.appendingPathComponent(name), options: .mappedIfSafe)
                guard bytes.count == (item.parts?[i].bytes ?? item.bytes),
                      hash(bytes) == (item.parts?[i].digest ?? item.digest) else { throw JournalError.invalid }
                try write(bytes, to: root.appendingPathComponent(name))
            }
        }
        try Task.checkCancellation()
        try commit(items, removing: [], restored: analyses)
        return conflicts
    }
}

extension Journal {
    // Keep deletion fencing, duplicate checks and commit in one actor turn.
    func importWrist(_ packet: WristPacket) throws -> Bool {
        guard loaded, let database else { throw JournalError.invalid }
        guard try !database.syncBlocks().contains(packet.id) else { return false }
        if let old = events.first(where: { $0.id == packet.id }) {
            guard (old.history?.first?.text ?? old.text) == packet.title,
                  abs((old.history?.first?.occurredAt ?? old.occurredAt).timeIntervalSince(packet.date)) < 1,
                  old.source == (packet.audio == nil ? .text : .audio) else { throw JournalError.occupied }
            if let audio = packet.audio {
                guard try original(old) == audio else { throw JournalError.occupied }
            }
            return false
        }
        if let audio = packet.audio {
            let file = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            defer { try? fm.removeItem(at: file) }
            try audio.write(to: file, options: .atomic)
            try addRecording(id: packet.id, date: packet.date, text: packet.title, chunks: [(file,packet.duration)])
        } else {
            let item = LifeEvent(id: packet.id, createdAt: Date(), occurredAt: packet.date, source: .text,
                                 text: packet.title, digest: nil, bytes: 0, schemaVersion: 1, processingStatus: "notRequired")
            try validate([item])
            try commit(events + [item], removing: [])
        }
        return true
    }
}

extension Journal {
    func importRoute(_ point: RoutePoint) throws {
        try importRoutes([point])
    }

    func importRoutes(_ points: [RoutePoint]) throws {
        guard loaded, let database, points.allSatisfy(\.valid) else { throw JournalError.invalid }
        var known = try database.syncBlocks()
        known.formUnion(events.map(\.id))
        var accepted = [LifeEvent]()
        let ordered = points.sorted {
            $0.timestamp == $1.timestamp ? $0.accuracy < $1.accuracy : $0.timestamp < $1.timestamp
        }
        guard let start = ordered.first?.timestamp else { return }
        var recent = events.compactMap(\.routePoint).filter { $0.timestamp >= start.addingTimeInterval(-900) }
        for point in ordered where known.insert(point.id).inserted {
            recent.removeAll { point.timestamp.timeIntervalSince($0.timestamp) >= 900 }
            if recent.contains(where: point.repeats) { continue }
            recent.append(point)
            accepted.append(LifeEvent(id: point.id, createdAt: Date(), occurredAt: point.timestamp, source: .text,
                                      text: "位置打点", digest: nil, bytes: 0, schemaVersion: point.sample == nil ? 5 : 6,
                                      processingStatus: "notRequired", routePoint: point))
        }
        guard !accepted.isEmpty else { return }
        try validate(accepted)
        try commit(events + accepted, removing: [])
    }
}

extension Journal {
    private func healthDatabase() throws -> EventDatabase {
        guard loaded, let database else { throw JournalError.invalid }
        return database
    }

    func healthInfo() throws -> HealthInventory { try healthDatabase().healthInfo() }
    func healthRows(on day: DateInterval) throws -> [HealthRecord] { try healthDatabase().bodyRows(day: day) }
    func healthAnchor(_ kind: HealthKind) throws -> Data? { try healthDatabase().healthState("HK." + kind.rawValue) }
    func saveHealth(_ samples: [HealthRecord], kind: HealthKind, anchor: Data) throws {
        guard samples.allSatisfy({ $0.kind == kind }), !anchor.isEmpty else { throw JournalError.invalid }
        try healthDatabase().saveHealth(samples, checkpoint: ("HK." + kind.rawValue, anchor))
    }
    func healthSource() throws -> UUID { try healthDatabase().healthSource() }
    func healthPage(after cursor: Int64) throws -> HealthTransfer? { try healthDatabase().bodyPage(after: cursor) }
    func healthCursor(_ source: UUID) throws -> Int64 {
        guard let data = try healthDatabase().healthState(source.uuidString) else { return 0 }
        return try JSONDecoder().decode(Int64.self, from: data)
    }
    func receiveHealth(_ page: HealthTransfer, source: UUID) throws {
        guard page.sequence > (try healthCursor(source)) else { throw JournalError.invalid }
        try healthDatabase().saveHealth(page.block.records(), checkpoint: (source.uuidString, try JSONEncoder().encode(page.sequence)))
    }
}
