import SwiftUI
import PhotosUI

struct StockView: View {
    let order: Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [OrderLine] = []
    @State private var photo: PhotosPickerItem?
    @State private var notify = false
    @State private var working = false
    @State private var issue: String?
    @State private var saved = false
    init(order: Bool) {
        self.order = order
        _rows = State(initialValue: order ? [] : [OrderLine(selected: true,name: "",amount: "1")])
    }
    var body: some View {
        Form {
            if order {
                Section {
                    PhotosPicker(selection: $photo, matching: .images) {
                        Label("选择订单截图", systemImage: "text.viewfinder")
                    }
                } footer: { Text("Apple Vision 在本机识别，不保存截图。只勾选要入库的行，核对品名、数量、单位。重新选择会替换候选列表。") }
            }
            if working { ProgressView() }
            if let issue { Text(issue).foregroundStyle(.red) }
            ForEach($rows) { $row in
                Section {
                    if order { Toggle(row.name.isEmpty ? "新食材" : row.name, isOn: $row.selected) }
                    if row.selected {
                        TextField("食材名称", text: $row.name)
                        HStack {
                            TextField("数量", text: $row.amount)
                            Divider()
                            TextField("单位，如克", text: $row.unit)
                        }
                        Toggle("有到期日", isOn: $row.dated)
                        if row.dated { DatePicker("到期日", selection: $row.expiry, displayedComponents: .date) }
                    }
                }
            }.onDelete { rows.remove(atOffsets: $0) }
            Button("增加一行") { rows.append(OrderLine(selected: true, name: "")) }
            if rows.contains(where: { $0.selected && $0.dated }) {
                Toggle("到期前一天上午 9 点提醒", isOn: $notify)
            }
        }
        .disabled(working || saved)
        .pageTitle(order ? "订单识别" : "食材入库")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(saved ? "完成" : "取消") { dismiss() }.disabled(working) }
            ToolbarItem(placement: .confirmationAction) {
                Button("确认入库") { working = true; Task { await save() } }
                    .disabled(working || saved || !rows.contains(where: \.selected))
            }
        }
        .interactiveDismissDisabled(working)
        .task(id: photo) {
            guard let photo else { return }
            working = true
            issue = nil
            defer { working = false }
            do {
                guard let bytes = try await photo.loadTransferable(type: Data.self) else { throw JournalError.missing }
                let suggestions = try await OrderReader.recognize(bytes)
                try Task.checkCancellation()
                rows = suggestions
                if rows.isEmpty { issue = "未识别出商品，可手动增加一行。" }
            } catch { rows = []; issue = "未能识别，请重选或手动录入。" }
        }
    }
    private func save() async {
        defer { working = false }
        do {
            let date = Date()
            let items = try rows.filter(\.selected).map { line -> LifeEvent in
                let batch = try line.ingredient(order: order)
                let detail = LifeDetails(kind: .stock, label: "食材入库", ingredient: batch)
                return LifeEvent.entry(id: line.id, batch.name + " · " + batch.quantity.description + batch.unit,
                                       date: date, details: detail)
            }
            try await library.journal.appendLife(items)
            saved = true
            await library.refresh()
            library.day = date
            if notify {
                let cal = Calendar.current
                for item in items {
                    guard let expiry = item.life?.ingredient?.expires else { continue }
                    guard let prior = cal.date(byAdding: .day, value: -1, to: expiry),
                          let due = cal.date(bySettingHour: 9, minute: 0, second: 0, of: prior),
                          (try? await KitchenAlerts.schedule(id: item.id, date: due, timer: false)) == true else {
                        issue = "已入库。部分提醒时间已过或通知不可用，请在库存查看到期日。"
                        continue
                    }
                }
            }
            if issue == nil { dismiss() }
        } catch { issue = error.localizedDescription }
    }
}
