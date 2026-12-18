import Foundation

enum LifeKind: String, Codable, CaseIterable {
    case activity, thought, stock, recipe, cooking
    var symbol: String {
        switch self {
        case .activity: "figure.walk"
        case .thought: "lightbulb"
        case .stock: "basket"
        case .recipe: "book"
        case .cooking: "frying.pan"
        }
    }
}
struct Ingredient: Codable, Equatable {
    let name: String
    let quantity: Decimal
    let unit: String
    let expires: Date?
    let fromOrder: Bool

    static func parse(_ string: String) -> Decimal? {
        let value = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: #"^[0-9]{1,7}(\.[0-9]{1,3})?$"#, options: .regularExpression) != nil,
              let result = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")), result > 0 else { return nil }
        return result
    }
}
struct Usage: Codable, Equatable, Identifiable {
    let id: UUID
    let amount: Decimal
}
struct RecipeVersion: Codable, Equatable {
    let family: UUID
    let version: Int
    let parent: UUID?
}
struct KitchenTimer: Codable, Equatable {
    let step: String
    let due: Date
}
struct CookingSession: Codable, Equatable {
    let recipeID: UUID?
    var timer: KitchenTimer?
    var ended: Date?
    var used: [Usage] = []
}
struct LifeDetails: Codable, Equatable {
    let kind: LifeKind
    let label: String
    var rating: Int?
    var related: [UUID] = []
    var ingredient: Ingredient?
    var recipe: RecipeVersion?
    var session: CookingSession?
    var references: [UUID] {
        related + (session?.used.map(\.id) ?? []) + [session?.recipeID,recipe?.parent].compactMap { $0 }
    }
}

extension LifeEvent {
    var displayTitle: String { life?.label ?? source.title }
    var searchableText: String { [text,attachmentName ?? "",life?.label ?? ""].joined(separator: " ") }
    var isCooking: Bool { life?.kind == .cooking && life?.session?.ended == nil }
    var isStructured: Bool { routePoint != nil || life?.ingredient != nil || life?.recipe != nil || life?.session != nil }
    static func entry(id: UUID = UUID(), _ text: String, date: Date, details: LifeDetails) -> Self {
        Self(id: id, createdAt: Date(), occurredAt: date, source: .text, text: text, digest: nil,
             bytes: 0, schemaVersion: 4, processingStatus: "notRequired", life: details)
    }
}

enum LifeError: LocalizedError {
    case invalid, stock, stale, duplicate
    var errorDescription: String? {
        switch self {
        case .invalid: "请检查名称、数量、评分和关联记录。"
        case .stock: "食材余量不足或批次已变动，请重新核对用量。"
        case .stale: "这次烹饪已结束或记录已变动，请返回刷新。"
        case .duplicate: "该操作已经保存，请勿重复提交。"
        }
    }
}

struct Inventory {
    let batches: [LifeEvent]
    private let quantities: [UUID: Decimal]
    init(_ events: [LifeEvent]) {
        batches = events.filter { $0.life?.ingredient != nil }.sorted {
            ($0.life?.ingredient?.expires ?? .distantFuture) < ($1.life?.ingredient?.expires ?? .distantFuture)
        }
        var amounts: [UUID:Decimal] = [:]
        for batch in batches { amounts[batch.id] = batch.life?.ingredient?.quantity }
        for event in events {
            for use in event.life?.session?.used ?? [] { amounts[use.id,default: 0] -= use.amount }
        }
        quantities = amounts
    }
    func remaining(_ id: UUID) -> Decimal { quantities[id] ?? 0 }
    var available: [LifeEvent] { batches.filter { remaining($0.id) > 0 } }
    static func check(_ items: [LifeEvent]) throws {
        guard items.contains(where: { $0.life != nil }) else { return }
        let lookup = Dictionary(uniqueKeysWithValues: items.map { ($0.id,$0) })
        var versions = Set<String>()
        for item in items {
            guard let detail = item.life else { continue }
            guard item.schemaVersion == 4, item.source == .text, !detail.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  detail.rating.map({ (1...5).contains($0) }) ?? true,
                  Set(detail.related).count == detail.related.count,
                  detail.references.allSatisfy({ $0 != item.id && lookup[$0] != nil }),
                  (detail.ingredient != nil) == (detail.kind == .stock),
                  (detail.recipe != nil) == (detail.kind == .recipe),
                  (detail.session != nil) == (detail.kind == .cooking) else { throw LifeError.invalid }
            if let batch = detail.ingredient {
                guard !batch.name.isEmpty, !batch.unit.isEmpty,
                      Ingredient.parse("\(batch.quantity)") != nil else { throw LifeError.invalid }
            }
            if let recipe = detail.recipe {
                guard (1...1_000_000).contains(recipe.version),
                      versions.insert(recipe.family.uuidString + "-\(recipe.version)").inserted else { throw LifeError.invalid }
                if let parent = recipe.parent {
                    guard let prior = lookup[parent]?.life?.recipe, prior.family == recipe.family,
                          prior.version < recipe.version else { throw LifeError.invalid }
                }
            }
            if let session = detail.session {
                if let recipe = session.recipeID, lookup[recipe]?.life?.recipe == nil { throw LifeError.invalid }
                guard Set(session.used.map(\.id)).count == session.used.count,
                      session.ended.map({ $0 >= item.occurredAt && session.timer == nil }) ?? session.used.isEmpty,
                      session.used.allSatisfy({ lookup[$0.id]?.life?.ingredient != nil && Ingredient.parse("\($0.amount)") != nil })
                else { throw LifeError.stock }
            }
        }
        guard Inventory(items).quantities.values.allSatisfy({ $0 >= 0 }) else { throw LifeError.stock }
    }
}

struct OrderLine: Identifiable {
    let id = UUID()
    var selected = false
    var name: String
    var amount = ""
    var unit = "份"
    var dated = false
    var expiry = Date()
    func ingredient(order: Bool) throws -> Ingredient {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let u = unit.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Ingredient.parse(amount), !n.isEmpty, !u.isEmpty else { throw LifeError.invalid }
        return Ingredient(name: n, quantity: value, unit: u, expires: dated ? expiry : nil, fromOrder: order)
    }
    static func candidates(_ lines: [String]) -> [Self] {
        let pattern = #"^(.+?)\s*[xX×*]?\s*([0-9]{1,7}(?:\.[0-9]{1,3})?)\s*(千克|公斤|毫升|kg|ml|克|斤|袋|包|盒|瓶|个|份|枚|升|g|L)\s*$"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return lines.prefix(100).compactMap { raw in
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard s.count >= 2, !["合计","配送","地址","订单","支付","收货","手机","电话","优惠","实付","运费","小计","¥","￥"].contains(where: s.contains),
                  s.range(of: #"[0-9]{7,}"#, options: .regularExpression) == nil,
                  s.rangeOfCharacter(from: .letters) != nil else { return nil }
            let ns = s as NSString
            guard let match = re.firstMatch(in: s, range: NSRange(location: 0,length: ns.length)) else {
                return Self(name: s)
            }
            return Self(name: ns.substring(with: match.range(at: 1)),
                        amount: ns.substring(with: match.range(at: 2)), unit: ns.substring(with: match.range(at: 3)))
        }
    }
}
