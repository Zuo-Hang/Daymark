import Foundation

enum PhotoMode: String, CaseIterable {
    case automatic, vision, manual
    var title: String {
        switch self {
        case .automatic: "自动 · 优先系统模型"
        case .vision: "自动 · 仅 Vision"
        case .manual: "仅手动分析"
        }
    }
}

struct PhotoVector: Codable, Equatable, Sendable {
    let version: String
    let bytes: Data

    var valid: Bool {
        !version.isEmpty && !bytes.isEmpty && bytes.count <= 65536 && bytes.count.isMultiple(of: 4)
    }
    // Compare only vectors produced by the same Vision revision and OS.
    func similarity(to other: Self) -> Double? {
        guard valid, version == other.version, bytes.count == other.bytes.count else { return nil }
        return bytes.withUnsafeBytes { lhs in
            other.bytes.withUnsafeBytes { rhs -> Double? in
                var dot = 0.0, a = 0.0, b = 0.0
                for i in stride(from: 0, to: bytes.count, by: 4) {
                    let x = Double(lhs.loadUnaligned(fromByteOffset: i, as: Float.self))
                    let y = Double(rhs.loadUnaligned(fromByteOffset: i, as: Float.self))
                    dot += x*y; a += x*x; b += y*y
                }
                let score = dot / sqrt(a*b)
                return score.isFinite ? min(1, max(-1, score)) : nil
            }
        }
    }
}

struct PhotoInsight: Codable, Equatable, Sendable {
    let ocr: String
    let labels: [String]
    let vector: PhotoVector?
    let note: String
    let originalDigest: String
}

struct PhotoOutput: Sendable {
    let details: PhotoInsight
    let insights: Insights
    let provider: String
}

protocol LocalPhotoProvider: Sendable {
    func inspect(_ data: Data, event: LifeEvent) async throws -> PhotoOutput
}

enum PhotoRules {
    static func tags(_ input: [String]) -> [String] {
        var seen = Set<String>()
        let cleaned = input.flatMap { $0.components(separatedBy: CharacterSet(charactersIn: "#,，、；;").union(.whitespacesAndNewlines)) }
            .map { String($0.lowercased().prefix(24)) }
        return Array(cleaned.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(12))
    }
    // Only infer activity at capture time. Never infer completion or ownership.
    static func activity(source: CaptureKind, screenshot: Bool, labels: [String], suggestion: String = "") -> String? {
        let scene = Set(labels)
        guard source == .camera, !screenshot, scene.isDisjoint(with: ["屏幕","文档","截图","收据"]) else { return nil }
        let actions = ["用餐","烹饪","阅读","运动","乘车","购物","办公","喝咖啡"]
        let candidate = suggestion.trimmingCharacters(in: .whitespacesAndNewlines)
        if actions.contains(candidate) { return candidate }
        let pairs = [
            ("烹饪", ["厨房","灶台"], ["锅具","蔬菜","食材"]),
            ("用餐", ["餐厅","餐桌","餐具"], ["美食","餐饮","甜点"]),
            ("喝咖啡", ["咖啡"], ["咖啡馆","杯子"]),
            ("阅读", ["书籍"], ["文字","书页"]),
            ("运动", ["健身房"], ["运动器械","跑步机"])
        ]
        let matches = pairs.filter { !scene.isDisjoint(with: $0.1) && !scene.isDisjoint(with: $0.2) }
        return matches.count == 1 ? matches[0].0 : nil
    }

    static func summarize(lines: [String], labels: [String], caption: String, screenshot: Bool) -> Insights {
        let raw = lines.joined(separator: "\n")
        let text = (raw + "\n" + caption).lowercased()
        var tags = [String]()
        let types: [(String,[String])] = [
            ("打车",["滴滴出行","网约车","快车","行程单","打车"]),
            ("订单",["订单号","订单详情","实付","下单时间","配送费"]),
            ("消费",["支付成功","实付","付款金额","交易金额","人民币"]),
            ("出行",["机场","火车站","登机口","车次","目的地"]),
            ("餐饮",["外卖","餐费","菜谱","用餐","美团","饿了么"]),
            ("聊天",["微信聊天","以下是新消息","撤回了一条消息"]),
            ("阅读",["读书笔记","章节","出版社","阅读进度"])
        ]
        for (tag, words) in types where words.contains(where: text.contains) { tags.append(tag) }
        if screenshot { tags.append("疑似截图") }
        if !lines.isEmpty { tags.append("含文字") }
        tags += labels
        if tags.isEmpty { tags = ["照片"] }
        let evidence = lines.filter { row in
            ["实付","金额","支付","起点","终点","目的地","上车","下车","出发","订单号","时间","¥","￥"].contains(where: row.contains)
        }
        var summary = [String]()
        let subjects = tags.filter { $0 != "含文字" && $0 != "照片" }
        if !subjects.isEmpty { summary.append("可能涉及" + subjects.prefix(4).joined(separator: "、") + "。") }
        var seen = Set<String>()
        let excerpts = (evidence + lines).filter { seen.insert($0).inserted }.prefix(5)
        let patterns = [
            ("起点", #"^(?:起点|出发地|上车点|上车地点)[：:\s]*(.+)$"#),
            ("终点", #"^(?:终点|目的地|下车点|下车地点)[：:\s]*(.+)$"#),
            ("时间", #"((?:\d{4}[-年/.])?\d{1,2}[-月/.]\d{1,2}日?\s*\d{1,2}[:：]\d{2})"#),
            ("实付", #"(?:实付(?:金额)?|实际支付|付款金额)[：:\s]*([¥￥]?\s*\d+(?:\.\d{1,2})?\s*元?)"#)
        ]
        if tags.contains("打车") || tags.contains("订单") || tags.contains("消费") {
            let fields = patterns.compactMap { name, pattern -> String? in
                guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
                for line in lines {
                    if let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                       let range = Range(match.range(at: 1), in: line) {
                        return name + "：" + String(line[range].prefix(60))
                    }
                }
                return nil
            }
            if !fields.isEmpty { summary.append(fields.joined(separator: " · ")) }
        }
        if summary.count < 2 && !excerpts.isEmpty {
            summary.append("画面文字摘录：" + String(excerpts.joined(separator: " · ").prefix(220)))
        }
        if summary.isEmpty { summary.append("未提取到可靠的画面内容，可手动补充说明。") }
        return Insights(summary: summary.joined(separator: "\n"), categories: self.tags(tags), findings: [])
    }
}

extension ProcessingRecord {
    func photo(for event: LifeEvent) -> Analysis? {
        history.last { $0.eventID == event.id && $0.revision == event.revision && $0.photo != nil }
    }
    func visiblePhoto(for event: LifeEvent) -> Analysis? {
        guard let value = photo(for: event), value.review != .rejected else { return nil }
        return value
    }
}

struct PhotoIndex {
    let entries: [(LifeEvent, Analysis)]
    init(events: [LifeEvent], records: [UUID: ProcessingRecord]) {
        entries = events.compactMap { event in
            records[event.id]?.visiblePhoto(for: event).map { (event, $0) }
        }
    }
    var counts: [(tag: String, count: Int)] {
        var result: [String:Int] = [:]
        for (_, item) in entries {
            for tag in Set(item.insights.categories) { result[tag, default: 0] += 1 }
        }
        return result.map { (tag: $0.key, count: $0.value) }.sorted {
            $0.count == $1.count ? $0.tag < $1.tag : $0.count > $1.count
        }
    }
    func similar(to event: LifeEvent, vector: PhotoVector) -> [LifeEvent] {
        var matches: [(LifeEvent, Double)] = []
        for (candidate, analysis) in entries where candidate.id != event.id {
            if let other = analysis.photo?.vector, let score = vector.similarity(to: other), score >= (vector.version == "pixel-grid-v1" ? 0.97 : 0.65) {
                matches.append((candidate,score))
            }
        }
        return matches.sorted { $0.1 > $1.1 }.prefix(6).map { $0.0 }
    }
}
