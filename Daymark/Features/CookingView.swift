import SwiftUI

struct Countdown: View {
    @Environment(\.daymarkTheme) private var theme
    let timer: KitchenTimer
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = Int(ceil(max(0,timer.due.timeIntervalSince(context.date))))
            Text(timer.step + " · " + (left == 0 ? "时间到" : String(format: "%02d:%02d", left/60,left%60)))
                .monospacedDigit().foregroundStyle(left == 0 ? Color.orange : theme.accent)
        }
    }
}

struct CookingView: View {
    let id: UUID
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var minutes = 5
    @State private var step = ""
    @State private var remind = false
    @State private var notes = ""
    @State private var rating = 0
    @State private var related = Set<UUID>()
    @State private var amounts: [UUID:String] = [:]
    @State private var busy = false
    @State private var issue: String?
    @State private var confirm = false
    @State private var capture: CaptureKind?
    private var session: LifeEvent? { library.events.first { $0.id == id } }
    var body: some View {
        let inventory = Inventory(library.events)
        Form {
            if let item = session, item.isCooking {
                Section {
                    LabeledContent("开始时间", value: item.occurredAt.formatted())
                    if let recipe = library.events.first(where: { $0.id == item.life?.session?.recipeID }) {
                        DisclosureGroup("查看做法 · v\(recipe.life?.recipe?.version ?? 1)") { Text(recipe.text) }
                    }
                }
                Section {
                    if let timer = item.life?.session?.timer {
                        Countdown(timer: timer).font(.title2.bold())
                        Button("结束本步计时") { updateTimer(nil) }
                    } else {
                        TextField("步骤名称，如焖煮", text: $step)
                        Stepper("计时 \(minutes) 分钟", value: $minutes, in: 1...360)
                        Toggle("到时发送本机通知", isOn: $remind)
                        Button("开始计时") {
                            updateTimer(KitchenTimer(step: step.isEmpty ? "当前步骤" : step,
                                                     due: Date(timeIntervalSinceNow: Double(minutes*60))))
                        }
                    }
                } header: { Text("分步计时") } footer: { Text("锁屏提醒依赖通知权限和系统设置。请自行看管火源。") }
                Section {
                    if inventory.available.isEmpty { Text("没有可用食材，仍可直接完成。").foregroundStyle(.secondary) }
                    ForEach(inventory.available) { batch in
                        if let stock = batch.life?.ingredient {
                            VStack(alignment: .leading) {
                                Text(stock.name + " · 可用 " + inventory.remaining(batch.id).description + stock.unit)
                                Text(batch.occurredAt.formatted() + " 入库").font(.caption).foregroundStyle(.secondary)
                                TextField("本次用量（可留空）", text: Binding(get: { amounts[batch.id] ?? "" },
                                    set: { amounts[batch.id] = $0 }))
                            }
                        }
                    }
                } header: { Text("实际消耗") } footer: { Text("确认完成时才扣减库存。留空表示未使用。") }
                Section("成品与感受") {
                    TextField("实际做法、口味和下次改进", text: $notes, axis: .vertical).lineLimit(3...10)
                    RatingPicker(rating: $rating)
                    HStack {
                        Button("拍照") { capture = .camera }
                        Spacer()
                        Button("选照片") { capture = .photo }
                        Spacer()
                        Button("语音评价") { capture = .audio }
                    }.buttonStyle(.borderless)
                    DisclosureGroup("关联记录 · 已选 \(related.count) 条") {
                        ForEach(library.events.filter { [.audio,.camera,.photo].contains($0.source) }) { media in
                            Toggle(media.linkLabel, isOn: Binding(get: { related.contains(media.id) },
                                set: { if $0 { related.insert(media.id) } else { related.remove(media.id) } }))
                        }
                    }
                    Text("新增照片和录音作为独立记录保存。请在离开前完成烹饪以保存关联、用量和评价。").font(.caption)
                }
                if let issue { Text(issue).foregroundStyle(.red) }
                Button("完成烹饪") { confirm = true }
                    .confirmationDialog("保存评价，结束计时并扣减填写的食材用量？", isPresented: $confirm, titleVisibility: .visible) {
                        Button("确认完成") { busy = true; Task { await finish() } }
                    }
            } else {
                Text("会话已结束，可在时间线查看。")
            }
        }.disabled(busy).pageTitle(session?.displayTitle ?? "烹饪")
        .daymarkSheet(item: $capture) { kind in
            Composer(kind: kind, selectedDay: Date(), onSaved: { newID in related.insert(newID) })
        }
    }
    private func updateTimer(_ timer: KitchenTimer?) {
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do {
                try await library.journal.setTimer(id, timer: timer)
                KitchenAlerts.cancel([id])
                await library.refresh()
                if let timer, remind {
                    if (try? await KitchenAlerts.schedule(id: id,date: timer.due,timer: true)) != true {
                        issue = "系统通知不可用，应用内倒计时仍在运行。"
                    }
                }
            } catch { issue = error.localizedDescription }
        }
    }
    private func finish() async {
        defer { busy = false }
        do {
            let uses = try amounts.compactMap { key, string -> Usage? in
                if string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
                guard let amount = Ingredient.parse(string) else { throw LifeError.invalid }
                return Usage(id: key, amount: amount)
            }
            try await library.journal.finishCooking(id, at: Date(), uses: uses, notes: notes,
                                                    rating: rating == 0 ? nil : rating, related: Array(related))
            KitchenAlerts.cancel([id])
            await library.refresh()
            let inventory = Inventory(library.events)
            KitchenAlerts.cancel(Set(uses.filter { inventory.remaining($0.id) == 0 }.map(\.id)))
            if let item = session { library.day = item.occurredAt }
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
