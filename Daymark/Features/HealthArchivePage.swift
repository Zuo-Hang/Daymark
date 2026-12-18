import SwiftUI

struct HealthArchivePage: View {
    @Environment(Library.self) private var library
    @State private var date = Date()
    @State private var rows: [HealthRecord] = []
    @State private var clear = false
    @State private var issue: String?
    @State private var selected: HealthKind?
    @State private var reload = UUID()

    private struct Load: Equatable {
        let date: Date
        let count: Int
        let refresh: UUID
    }

    var body: some View {
        List {
            Section {
                LabeledContent("本机样本", value: library.health.count.formatted())
                if let start = library.health.first, let end = library.health.last {
                    HStack {
                        Button("最早 " + start.formatted(date: .numeric, time: .omitted)) { date = start }
                        Spacer()
                        Button("最近 " + end.formatted(date: .numeric, time: .omitted)) { date = end }
                    }.buttonStyle(.borderless)
                }
                Toggle("同步健康档案到 Mac", isOn: Binding(get: { library.sync.healthEnabled },
                                                          set: library.sync.includeHealth))
                Text(library.sync.message).font(.footnote).foregroundStyle(.secondary)
                if !library.sync.enabled { Text("局域网自动同步已暂停").foregroundStyle(.secondary) }
                if library.health.count > 0 {
                    Button("删除本机健康档案", role: .destructive) { clear = true }
                }
            } footer: {
                Text("两端均需开启并已配对。手机单向发送全部归档样本，包含已保存的训练路线。删除只影响本机，已导出的备份和其他设备副本仍保留。")
            }
            Section {
                DatePicker("按开始日期查看", selection: $date, displayedComponents: .date)
                Picker("类型", selection: $selected) {
                    Text("全部").tag(nil as HealthKind?)
                    ForEach(HealthKind.allCases, id: \.self) { kind in Text(kind.title).tag(Optional(kind)) }
                }
                if let issue { Text(issue) }
                if library.healthError { Text("健康档案暂不可读") }
            } footer: {
                Text("按当前时区展示已保存的原始样本，包含不同来源和历史版本。样本可能重叠，不能直接相加。")
            }
            let shown = rows.filter { selected == nil || $0.kind == selected }
            Section("当天样本 · " + String(shown.count)) {
                if shown.isEmpty { Text("没有匹配的本地样本").foregroundStyle(.secondary) }
                ForEach(shown) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent(row.kind.title, value: formatted(row))
                        Text(row.date.formatted(date: .omitted, time: .standard) + " · " + row.source)
                            .font(.caption).foregroundStyle(.secondary)
                        if let start = row.points?.first {
                            Text("起点 " + String(format: "%.5f, %.5f", start.latitude, start.longitude))
                                .font(.caption)
                        }
                    }
                }
            }
        }
        .navigationTitle("健康档案")
        .toolbar { Button("刷新", systemImage: "arrow.clockwise") { reload = UUID() } }
        .task(id: Load(date: date, count: library.health.count, refresh: reload)) {
            rows = []
            do {
                let range = Calendar.current.dateInterval(of: .day, for: date)!
                let result = try await library.journal.healthRows(on: range)
                try Task.checkCancellation()
                rows = result
            } catch { if !Task.isCancelled { issue = "读取失败，请重试。" } }
        }
        .confirmationDialog("删除全部本机健康样本并停止导入和健康同步？本机将拦截这些样本再次自动导入。", isPresented: $clear, titleVisibility: .visible) {
            Button("删除本机健康档案", role: .destructive) {
                #if os(iOS)
                library.healthImport.configure(false, routes: false, library: library)
                #endif
                library.sync.includeHealth(false)
                Task {
                    do {
                        try await library.remove([], clearHealth: true)
                        rows = []
                    } catch { issue = "删除未完成，请重试。" }
                }
            }
        }
    }

    private func formatted(_ row: HealthRecord) -> String {
        var label = ""
        if let code = row.code {
            if row.kind == .sleep {
                label = [0:"卧床", 1:"未分期", 2:"清醒", 3:"核心", 4:"深度", 5:"快速眼动"][code] ?? "阶段 \(code)"
            } else {
                label = [52:"步行", 37:"跑步", 13:"骑行", 24:"徒步", 46:"游泳"][code] ?? "类型 \(code)"
            }
            label += " · "
        }
        return label + row.value.formatted(.number.precision(.fractionLength(0...3))) + " " + row.kind.unit
    }
}
