import SwiftUI

private enum KitchenPage: String, CaseIterable { case pantry = "库存", recipes = "菜谱", history = "烹饪记录" }
private enum KitchenRoute: Identifiable {
    case stock, order, recipe(LifeEvent?), start(LifeEvent?)
    var id: String {
        switch self {
        case .stock: "stock"
        case .order: "order"
        case .recipe(let event): "recipe" + (event?.id.uuidString ?? "")
        case .start(let event): "start" + (event?.id.uuidString ?? "")
        }
    }
}
struct KitchenView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var page = KitchenPage.pantry
    @State private var route: KitchenRoute?
    @State private var selected: UUID?
    var body: some View {
        let inventory = Inventory(library.events)
        let active = library.events.filter(\.isCooking)
        List {
            Section {
                if active.isEmpty {
                    Button { route = .start(nil) } label: {
                        Label("开始烹饪", systemImage: "frying.pan.fill")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: DS.control)
                    }.buttonStyle(.borderedProminent)
                }
                ForEach(active) { event in
                    NavigationLink { CookingView(id: event.id) } label: {
                        VStack(alignment: .leading) {
                            Label("继续 · " + event.displayTitle, systemImage: "flame.fill")
                            if let timer = event.life?.session?.timer { Countdown(timer: timer) }
                        }
                    }
                }
                if !active.isEmpty { Button("再做一道菜") { route = .start(nil) } }
                Picker("厨房", selection: $page) {
                    ForEach(KitchenPage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
            }
            switch page {
            case .pantry:
                Section {
                    Button { route = .stock } label: { Label("添加食材", systemImage: "plus.circle") }
                    Button { route = .order } label: { Label("从订单截图入库", systemImage: "text.viewfinder") }
                }
                Section("可用批次 · \(inventory.available.count)") {
                    if inventory.available.isEmpty {
                        ContentUnavailableView("库存为空", systemImage: "basket", description: Text("先添加食材，也可以直接开始烹饪。"))
                    }
                    ForEach(inventory.available) { item in
                        if let stock = item.life?.ingredient {
                            NavigationLink { EventDetail(event: item) } label: {
                                VStack(alignment: .leading, spacing: DS.gap / 2) {
                                    LabeledContent(stock.name, value: inventory.remaining(item.id).description + stock.unit)
                                    if let expiry = stock.expires {
                                        let left = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()),
                                            to: Calendar.current.startOfDay(for: expiry)).day ?? 0
                                        Text(left < 0 ? "已过到期日" : left == 0 ? "今天到期" : "还有 \(left) 天到期")
                                            .font(.caption).foregroundStyle(left <= 2 ? Color.orange : Color.secondary)
                                    } else { Text("未设置到期日").font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                        }
                    }
                }
            case .recipes:
                Section {
                    Button { route = .recipe(nil) } label: { Label("新建菜谱", systemImage: "book.closed") }
                }
                let recipes = library.events.filter { $0.life?.recipe != nil }
                ForEach(recipes) { recipe in
                    Section {
                        NavigationLink { EventDetail(event: recipe) } label: {
                            Label(recipe.displayTitle + " · v" + String(recipe.life?.recipe?.version ?? 1), systemImage: "book")
                        }
                        Text(recipe.text).lineLimit(3).font(.callout).foregroundStyle(.secondary)
                        HStack {
                            Button("按此版烹饪") { route = .start(recipe) }
                            Spacer()
                            Button("派生新版本") { route = .recipe(recipe) }
                        }.buttonStyle(.borderless)
                    }
                }
                if recipes.isEmpty { ContentUnavailableView("还没有菜谱", systemImage: "book") }
            case .history:
                let cooked = library.events.filter { $0.life?.session?.ended != nil }
                let groups = Dictionary(grouping: cooked.filter { $0.life?.rating != nil }, by: \.displayTitle)
                let repeated = groups.keys.filter { (groups[$0]?.count ?? 0) >= 2 }.sorted()
                if !repeated.isEmpty {
                    Section("重复做过的菜 · 个人评分") {
                        ForEach(repeated,id: \.self) { name in
                            let ratings = groups[name]?.compactMap { $0.life?.rating } ?? []
                            let mean = Double(ratings.reduce(0,+)) / Double(max(1,ratings.count))
                            LabeledContent(name, value: "\(ratings.count) 次 · 均分 " + mean.formatted(.number.precision(.fractionLength(1))))
                        }
                    }
                }
                if cooked.isEmpty { ContentUnavailableView("暂无烹饪记录", systemImage: "fork.knife") }
                ForEach(cooked) { event in
                    NavigationLink { EventDetail(event: event) } label: { Text(event.linkLabel) }
                }
            }
        }
        .pageTitle("厨房")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        .daymarkSheet(item: $route) { route in
            NavigationStack {
                switch route {
                case .stock: StockView(order: false)
                case .order: StockView(order: true)
                case .recipe(let base): RecipeForm(parent: base, cooking: false) { _ in page = .recipes }
                case .start(let base): RecipeForm(parent: base, cooking: true) { id in selected = id }
                }
            }
        }
        .navigationDestination(item: $selected) { id in CookingView(id: id) }
    }
}

private struct RecipeForm: View {
    let parent: LifeEvent?
    let cooking: Bool
    let saved: (UUID) -> Void
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var steps: String
    @State private var id = UUID()
    @State private var busy = false
    @State private var issue: String?
    init(parent: LifeEvent?, cooking: Bool, saved: @escaping (UUID) -> Void) {
        self.parent = parent
        self.cooking = cooking
        self.saved = saved
        _name = State(initialValue: parent?.displayTitle ?? "")
        _steps = State(initialValue: parent?.text ?? "")
    }
    var body: some View {
        Form {
            TextField("菜名", text: $name)
            if let base = parent?.life?.recipe {
                Text("基于菜谱 v\(base.version)，原版本保持不变。").font(.caption)
            }
            if !cooking {
                TextField("食材、用量和做法", text: $steps, axis: .vertical).lineLimit(6...16)
            } else {
                Text("开始后会保存到时间线。可在厨房继续计时、添加评价并确认实际用量。")
            }
            if let issue { Text(issue).foregroundStyle(.red) }
        }.pageTitle(cooking ? "开始烹饪" : "个人菜谱")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
            ToolbarItem(placement: .confirmationAction) {
                Button(cooking ? "开始" : "保存") { busy = true; Task { await save() } }
                    .disabled(busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              (!cooking && steps.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
    }
    private func save() async {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let details: LifeDetails
        if cooking {
            details = LifeDetails(kind: .cooking, label: title, session: CookingSession(recipeID: parent?.id))
        } else {
            let family = parent?.life?.recipe?.family ?? UUID()
            let version = library.events.compactMap { $0.life?.recipe }.filter { $0.family == family }.map(\.version).max() ?? 0
            let recipe = RecipeVersion(family: family, version: version + 1, parent: parent?.id)
            details = LifeDetails(kind: .recipe, label: title, recipe: recipe)
        }
        let date = Date()
        do {
            let item = LifeEvent.entry(id: id, cooking ? "开始烹饪 · " + title : steps, date: date, details: details)
            try await library.journal.appendLife([item])
            await library.refresh()
            library.day = date
            dismiss()
            saved(id)
        } catch { issue = error.localizedDescription; busy = false }
    }
}
