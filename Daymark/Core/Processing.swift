import Foundation

struct TranscriptPart: Codable, Equatable, Identifiable, Sendable {
    let id: Int
    let text: String
    let duration: Double
}

struct Finding: Codable, Equatable, Sendable {
    enum Kind: String, Codable { case thought = "想法", decision = "决策", question = "问题", action = "计划" }
    let kind: Kind
    let quote: String
}

struct Insights: Codable, Equatable, Sendable {
    let summary: String
    let categories: [String]
    let findings: [Finding]
}

enum Review: String, Codable { case pending, accepted, rejected }
enum JobState: String, Codable { case queued, running, failed, cancelled }

struct ProcessingJob: Codable, Equatable, Identifiable {
    let id: UUID
    let eventID: UUID
    let revision: Int
    let created: Date
    let automatic: Bool
    let language: String
    var state: JobState = .queued
    var segments: [TranscriptPart] = []
    var issue: String?
}

struct Analysis: Codable, Equatable, Identifiable {
    let id: UUID
    let eventID: UUID
    let revision: Int
    let created: Date
    let provider: String
    let speech: String?
    let segments: [TranscriptPart]
    let insights: Insights
    let previous: UUID?
    var review: Review = .pending
    var inputRange: String?
    var photo: PhotoInsight?
    var transcript: String { segments.map(\.text).joined(separator: "\n") }
    var searchable: String {
        ([transcript, insights.summary, photo?.ocr ?? ""] + insights.categories + insights.findings.map(\.quote)).joined(separator: "\n")
    }
}

struct ProcessingRecord: Codable, Equatable, Identifiable {
    let id: UUID
    var job: ProcessingJob?
    var history: [Analysis] = []
    var hasActiveJob: Bool { job?.state == .queued || job?.state == .running }
    func latest(for event: LifeEvent) -> Analysis? {
        guard let value = history.last, value.eventID == event.id, value.revision == event.revision else { return nil }
        return value
    }
    func validate(for event: LifeEvent) throws {
        guard event.id == id, Set(history.map(\.id)).count == history.count else { throw JournalError.invalid }
        func valid(_ parts: [TranscriptPart]) -> Bool {
            parts.count <= (event.source == .audio ? event.transcriptionCount : 0) &&
            parts.enumerated().allSatisfy { $0.offset == $0.element.id && $0.element.duration.isFinite && $0.element.duration > 0 }
        }
        if let job {
            guard job.eventID == id, job.revision == event.revision, valid(job.segments),
                  !history.contains(where: { $0.id == job.id }) else { throw JournalError.invalid }
        }
        var known = Set<UUID>()
        for value in history {
            guard value.eventID == id, (1...event.revision).contains(value.revision), valid(value.segments),
                  value.segments.count == (event.source == .audio ? event.transcriptionCount : 0),
                  !value.provider.isEmpty, !value.insights.summary.isEmpty,
                  value.previous.map({ known.contains($0) }) ?? true else { throw JournalError.invalid }
            if let photo = value.photo {
                guard event.isPhoto, event.digest == photo.originalDigest, photo.ocr.count <= 24000,
                      photo.vector?.valid != false, value.insights.categories.count <= 12,
                      value.insights.categories == PhotoRules.tags(value.insights.categories)
                else { throw JournalError.invalid }
            }
            let source = value.revision == event.revision ? event.text : event.history![value.revision - 1].text
            let evidence = source + "\n" + value.transcript
            guard value.insights.findings.allSatisfy({ !$0.quote.isEmpty && evidence.contains($0.quote) })
            else { throw JournalError.invalid }
            known.insert(value.id)
        }
    }
}

extension LifeEvent {
    var revision: Int { (history?.count ?? 0) + 1 }
    var isPhoto: Bool { source == .photo || source == .camera }
    var canAnalyze: Bool { routePoint == nil && (isPhoto || source == .audio || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
}

protocol InsightProvider: Sendable {
    var identifier: String { get }
    func analyze(_ text: String) async throws -> Insights
}

protocol TranscriptProvider: Sendable {
    var identifier: String { get }
    func transcribe(_ url: URL, index: Int, language: String) async throws -> TranscriptPart
}

enum AnalysisFailure: LocalizedError {
    case noText, stale, denied, unavailable, recognition, timedOut
    var errorDescription: String? {
        switch self {
        case .noText: "没有可整理的文字或可识别的语音。"
        case .stale: "记录或任务已改变，请刷新后重试。"
        case .denied: "未授权语音识别。请在系统设置中允许后重试。"
        case .unavailable: "当前设备或语言暂不支持本机转录。没有上传音频。"
        case .recognition: "未能识别这段录音。请检查音频和语言设置后重试。"
        case .timedOut: "语音识别超时。已保留完成的分段。"
        }
    }
}

struct ExtractiveProvider: InsightProvider {
    let identifier = "Daymark 本机摘录 · 1.0"
    private let labels: [(String,[String])] = [
        ("饮食",["吃饭","早餐","午餐","晚餐","菜谱","烹饪","食材","做饭","汤底"]),
        ("运动",["跑步","健身","骑行","游泳","散步","公里","锻炼"]),
        ("工作",["会议","项目","上线","评审","代码","客户","同事"]),
        ("学习",["学习","课程","读书","阅读","笔记","复习"]),
        ("出行",["飞机","高铁","地铁","旅行","出差"]),
        ("消费",["花了","付款","买了","消费","元钱"]),
        ("社交",["朋友","聚会","聚餐","家人"]),
        ("思考",["我觉得","我认为","假设","我想","决定","反思","想法","为什么"])
    ]
    func analyze(_ text: String) async throws -> Insights {
        try Task.checkCancellation()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AnalysisFailure.noText }
        var sentences: [String] = []
        var line = ""
        for c in trimmed {
            line.append(c)
            if "。！？!?；\n".contains(c) || line.count >= 140 {
                let part = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !part.isEmpty { sentences.append(part) }
                line = ""
            }
        }
        if !line.isEmpty { sentences.append(line) }
        var findings: [Finding] = []
        for sentence in sentences {
            let kind: Finding.Kind
            if sentence.contains("？") || sentence.contains("?") || sentence.contains("为什么") { kind = .question }
            else if ["决定","选择了","不再","因为"].contains(where: sentence.contains) { kind = .decision }
            else if ["计划","准备","明天要","下一步","打算"].contains(where: sentence.contains) { kind = .action }
            else if ["我觉得","想法","我想","我认为","假设","反思"].contains(where: sentence.contains) { kind = .thought }
            else { continue }
            let item = Finding(kind: kind, quote: sentence)
            if !findings.contains(item) { findings.append(item) }
            if findings.count == 12 { break }
        }
        let categories = labels.compactMap { label, words in words.contains(where: trimmed.contains) ? label : nil }
        let selected = Set([sentences.first, findings.first?.quote, sentences.last].compactMap { $0 })
        var seen = Set<String>()
        let excerpts = sentences.filter { selected.contains($0) && seen.insert($0).inserted }
        let summary = String(excerpts.joined(separator: " … ").prefix(240))
        return Insights(summary: summary, categories: categories, findings: findings)
    }
}
