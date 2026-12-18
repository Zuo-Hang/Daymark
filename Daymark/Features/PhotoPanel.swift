import SwiftUI

struct PhotoPanel: View {
    let event: LifeEvent
    let result: Analysis
    @Environment(Library.self) private var library
    @State private var editing = false
    @State private var issue: String?
    @State private var similar: [LifeEvent] = []
    @State private var searched = false
    @State private var searching = false

    var body: some View {
        if let detail = result.photo {
            HStack {
                Label("本机补充", systemImage: "sparkles").font(.headline)
                Spacer()
                Text(result.review.label).font(.caption).foregroundStyle(.secondary)
            }
            Text(verbatim: result.insights.summary).textSelection(.enabled)
            if !result.insights.categories.isEmpty {
                Text(verbatim: result.insights.categories.map { "#" + $0 }.joined(separator: "  "))
                    .foregroundStyle(.tint).font(.subheadline.weight(.medium))
            }
            if !detail.ocr.isEmpty {
                DisclosureGroup("画面文字") {
                    Text(verbatim: detail.ocr).textSelection(.enabled).font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            DisclosureGroup("分析依据") {
                VStack(alignment: .leading, spacing: DS.feedGap) {
                    Text(result.provider)
                    if !detail.labels.isEmpty { Text("视觉分类 · " + detail.labels.joined(separator: "、")) }
                    if !detail.note.isEmpty { Text(detail.note) }
                    Text("基于原图和第 \(result.revision) 版说明，结果可能有误。")
                }.font(DS.meta).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("确认") { review(.accepted) }.disabled(result.review == .accepted)
                Button("修改补充和标签") { editing = true }.disabled(library.service.records[event.id]?.job != nil)
                Button("拒绝") { review(.rejected) }.disabled(result.review == .rejected)
            }.buttonStyle(.borderless)
            if let issue { Text(issue).font(DS.meta).foregroundStyle(.red) }
            if let vector = detail.vector, result.review != .rejected {
                Button("查找相似照片", systemImage: "photo.on.rectangle") {
                    let index = PhotoIndex(events: library.events, records: library.service.records)
                    searching = true
                    Task {
                        similar = await Task.detached(priority: .userInitiated) {
                            index.similar(to: event, vector: vector)
                        }.value
                        searched = true
                        searching = false
                    }
                }.disabled(searching)
                if searching { ProgressView() }
                let visible = similar.filter { item in
                    library.events.contains(item) && library.service.records[item.id]?.visiblePhoto(for: item) != nil
                }
                if searched && visible.isEmpty { Text("尚未找到相似的已分析照片").font(DS.meta) }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(visible) { item in
                            NavigationLink { EventDetail(event: item) } label: {
                                FeedPhoto(event: item, square: true).frame(width: 88, height: 88)
                                    .clipShape(RoundedRectangle(cornerRadius: DS.gap))
                            }.accessibilityLabel("查看相似照片")
                        }
                    }
                }
            }
            Divider().daymarkSheet(isPresented: $editing) { PhotoCorrection(result: result) }
        }
    }
    private func review(_ choice: Review) {
        Task {
            do { try await library.journal.review(result, as: choice); await library.service.reload() }
            catch { issue = error.localizedDescription }
        }
    }
}

private struct PhotoCorrection: View {
    let result: Analysis
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var summary: String
    @State private var tags: String
    @State private var issue: String?
    @State private var saving = false
    init(result: Analysis) {
        self.result = result
        _summary = State(initialValue: result.insights.summary)
        _tags = State(initialValue: result.insights.categories.joined(separator: " "))
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("补充说明") { TextField("补充说明", text: $summary, axis: .vertical).lineLimit(4...14) }
                Section("标签 · 空格或逗号分隔") {
                    TextField("例如 出行 订单", text: $tags, axis: .vertical)
                    Text("保存为已确认的新版本。保留前 12 个不同标签，每个最多 24 字。").font(DS.meta)
                    Text(PhotoRules.tags([tags]).map { "#" + $0 }.joined(separator: "  ")).foregroundStyle(.tint)
                }
                if let issue { Text(issue).foregroundStyle(.red) }
            }.pageTitle("修改本机补充")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            saving = true
                            Task {
                                do {
                                    try await library.journal.correctPhoto(result, summary: summary, tags: tags)
                                    await library.service.reload()
                                    dismiss()
                                } catch { issue = error.localizedDescription; saving = false }
                            }
                        }.disabled(saving || summary.count > 2000 || summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }
    }
}

struct TagOverview: View {
    @Environment(Library.self) private var library
    @Environment(\.daymarkTheme) private var theme
    @State private var confirmed = false
    @State private var days = 0
    @State private var selected: String?
    var body: some View {
        let cutoff = Calendar.current.date(byAdding: .day, value: 1 - days, to: Calendar.current.startOfDay(for: Date())) ?? Date()
        let events = library.events.filter { event in
            guard event.isPhoto, days == 0 || (event.occurredAt >= cutoff && event.occurredAt <= Date()) else { return false }
            return !confirmed || library.service.records[event.id]?.visiblePhoto(for: event)?.review == .accepted
        }
        let index = PhotoIndex(events: events, records: library.service.records)
        let counts = index.counts
        let matches = index.entries.filter { entry in selected.map { entry.1.insights.categories.contains($0) } ?? true }
        let activeDays = Set(matches.map { Calendar.current.startOfDay(for: $0.0.occurredAt) }).count
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DS.gap) {
                Picker("统计范围", selection: $days) {
                    Text("近 7 天").tag(7)
                    Text("近 30 天").tag(30)
                    Text("全部").tag(0)
                }.pickerStyle(.segmented)
                Toggle("仅已确认", isOn: $confirmed)
                Text("按照片统计，同一张照片可有多个标签。已拒绝的结果不计入。").font(DS.meta).foregroundStyle(.secondary)
                if counts.isEmpty {
                    ContentUnavailableView("暂无照片标签", systemImage: "number", description: Text("保存新照片，或在旧照片详情中点「本机解析」。"))
                } else {
                    ForEach(counts.filter { selected == nil || $0.tag == selected }, id: \.tag) { item in
                        Button { selected = item.tag } label: {
                            HStack {
                                Text("#" + item.tag).font(.subheadline.bold()).frame(maxWidth: .infinity, alignment: .leading)
                                ProgressView(value: Double(item.count), total: Double(index.entries.count)).frame(maxWidth: .infinity)
                                Text(String(item.count)).monospacedDigit()
                            }.padding(.vertical, DS.feedGap)
                        }.foregroundStyle(selected == item.tag ? theme.accent : Color.primary)
                    }
                }
                HStack {
                    Text((selected.map { "#" + $0 + " · " } ?? "") + "\(matches.count) 张 · \(activeDays) 天").font(.headline)
                    Spacer()
                    if selected != nil { Button("清除筛选") { selected = nil } }
                }
                ForEach(matches.map { $0.0 }) { event in
                    NavigationLink { EventDetail(event: event) } label: {
                        HStack {
                            FeedPhoto(event: event, square: true).frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: DS.gap))
                            VStack(alignment: .leading) {
                                Text(library.service.records[event.id]?.visiblePhoto(for: event)?.insights.summary ?? "").lineLimit(2)
                                Text(event.occurredAt.formatted()).font(DS.meta).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(DS.inset)
        }.pageTitle("照片标签")
            .onChange(of: days) { _, _ in selected = nil }
            .onChange(of: confirmed) { _, _ in selected = nil }
    }
}
