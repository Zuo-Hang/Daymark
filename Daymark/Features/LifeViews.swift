import SwiftUI

struct RatingPicker: View {
    @Binding var rating: Int
    var body: some View {
        Picker("个人评价", selection: $rating) {
            Text("不评分").tag(0)
            ForEach(1...5, id: \.self) { value in Text("\(value) 星").tag(value) }
        }
    }
}

struct LifeComposer: View {
    let thought: Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var date: Date
    @State private var text = ""
    @State private var category: String
    @State private var custom = ""
    @State private var reason = ""
    @State private var rating = 0
    @State private var related: UUID?
    @State private var busy = false
    @State private var issue: String?
    @State private var id = UUID()
    init(thought: Bool, date: Date) {
        self.thought = thought
        _date = State(initialValue: Calendar.current.isDateInToday(date) ? Date() : date)
        _category = State(initialValue: thought ? "想法" : "饮食")
    }
    private var categories: [String] {
        thought ? ["想法","问题与假设","决策","观点变化","哲学思考","技术构想","产品创意","反思","自定义"] :
            ["饮食","运动","工作","学习","出行","阅读","消费","社交","自定义"]
    }
    private var label: String { category == "自定义" ? custom.trimmingCharacters(in: .whitespacesAndNewlines) : category }
    var body: some View {
        Form {
            DatePicker("发生时间", selection: $date)
            Picker("类型", selection: $category) {
                ForEach(categories, id: \.self) { Text($0).tag($0) }
            }
            if category == "自定义" { TextField("类型名称", text: $custom) }
            TextField(thought ? "写下此刻的想法" : "发生了什么？", text: $text, axis: .vertical).lineLimit(3...12)
            if thought {
                TextField("理由、证据或其他选择（可选）", text: $reason, axis: .vertical).lineLimit(2...8)
            } else { RatingPicker(rating: $rating) }
            Picker(thought ? "先前观点或相关经历" : "关联记录", selection: $related) {
                Text("无").tag(nil as UUID?)
                ForEach(library.events) { item in
                    Text(item.linkLabel).tag(Optional(item.id))
                }
            }
            if let issue { Text(issue).foregroundStyle(.red) }
        }.pageTitle(thought ? "记录思想" : "记录生活")
        .interactiveDismissDisabled(!text.isEmpty || busy)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    busy = true
                    let details = LifeDetails(kind: thought ? .thought : .activity, label: label, rating: rating == 0 ? nil : rating,
                                              related: related.map { [$0] } ?? [])
                    let body = text + (reason.isEmpty ? "" : "\n理由与依据：" + reason)
                    let event = LifeEvent.entry(id: id, body, date: date, details: details)
                    Task {
                        do {
                            try await library.journal.appendLife([event])
                            await library.refresh()
                            library.day = date
                            await library.service.submit(event, automaticRequest: true)
                            dismiss()
                        } catch { issue = error.localizedDescription; busy = false }
                    }
                }.disabled(busy || label.isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}

extension LifeEvent {
    var linkLabel: String {
        occurredAt.formatted(date: .abbreviated, time: .shortened) + " · " + displayTitle + " " + String(text.prefix(22))
    }
    var deletePrompt: String {
        if life?.session?.used.isEmpty == false { return "删除这次烹饪记录？对应食材将退回库存，关联照片和录音仍保留。" }
        if life?.ingredient != nil { return "删除食材批次及关联用量？其他烹饪记录仍保留。" }
        return "永久删除这条记录及本地原件、转录和摘要？其他记录中的链接也会移除。"
    }
}

struct LifeContext: View {
    let event: LifeEvent
    @Environment(Library.self) private var library
    var body: some View {
        let links = event.life?.references ?? []
        let related = library.events.filter { links.contains($0.id) || $0.life?.references.contains(event.id) == true }
        if let detail = event.life {
            VStack(alignment: .leading, spacing: DS.gap) {
                Label(detail.label, systemImage: detail.kind.symbol).font(.headline)
                if let rating = detail.rating { Text("个人评价 · \(rating) / 5") }
                if let ingredient = detail.ingredient {
                    Text("剩余 \(Inventory(library.events).remaining(event.id).description) \(ingredient.unit)")
                    if let expiry = ingredient.expires { Text("到期日 " + expiry.formatted(date: .abbreviated,time: .omitted)) }
                    if ingredient.fromOrder { Text("来源 · 订单截图，经手动确认") }
                }
                if let recipe = detail.recipe { Text("菜谱版本 v\(recipe.version)") }
                if let session = detail.session {
                    if let ended = session.ended {
                        Text("用时 \(max(0, Int(ended.timeIntervalSince(event.occurredAt)/60))) 分钟")
                        ForEach(session.used) { usage in
                            if let batch = related.first(where: { $0.id == usage.id })?.life?.ingredient {
                                Text(batch.name + " · " + usage.amount.description + batch.unit)
                            }
                        }
                    } else {
                        NavigationLink("继续烹饪") { CookingView(id: event.id) }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).panel()
        }
        if !related.isEmpty {
            DisclosureGroup("关联记录 · \(related.count)") {
                ForEach(related) { item in
                    NavigationLink(item.linkLabel) { EventDetail(event: item) }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, DS.gap / 2)
                }
            }
        }
    }
}
