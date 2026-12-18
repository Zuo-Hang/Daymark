import SwiftUI

extension JobState {
    var label: String {
        switch self { case .queued: "排队中"; case .running: "处理中"; case .failed: "失败"; case .cancelled: "已取消" }
    }
}
extension Review {
    var label: String {
        switch self { case .accepted: "已确认"; case .pending: "待确认"; case .rejected: "已拒绝" }
    }
}
struct AnalysisPanel: View {
    let event: LifeEvent
    @Binding var part: Int
    @Environment(Library.self) private var library
    @State private var send = false
    @State private var revising: Analysis?
    @State private var draft = ""
    @State private var saving = false
    @State private var saveIssue: String?
    @State private var edit: Analysis?
    @State private var correction = ""
    @State private var erase = false
    @State private var issue: String?
    private var service: ProcessingService { library.service }
    private var record: ProcessingRecord? { service.records[event.id] }
    private var latest: Analysis? { record?.latest(for: event) }
    private var summary: Analysis? {
        guard event.isPhoto else { return latest }
        return record?.history.last { $0.inputRange != nil && $0.revision == event.revision }
    }
    private var history: [Analysis] {
        let localID = record?.photo(for: event)?.id
        let summaryID = summary?.id
        return record?.history.filter { $0.id != localID && $0.id != summaryID } ?? []
    }
    var body: some View {
        VStack(alignment: .leading, spacing: DS.gap) {
            Label("记录整理", systemImage: "text.magnifyingglass").font(.headline)
            if let job = record?.job {
                JobLine(job: job, event: event)
            }
            if let photo = record?.photo(for: event) {
                PhotoPanel(event: event, result: photo).id(photo.id)
            }
            if let latest = summary,
               latest.photo == nil {
                if !latest.segments.isEmpty {
                    DisclosureGroup("本机转录 · \(latest.segments.count) 段") {
                        ForEach(latest.segments) { segment in
                            VStack(alignment: .leading, spacing: DS.gap) {
                                Button("定位原声 · 第 \(segment.id+1) 段") { part = segment.id }
                                Text(verbatim: segment.text.isEmpty ? "此段未识别到语音" : segment.text).textSelection(.enabled)
                                if record?.job == nil {
                                    Button("校正此段") { part = segment.id; correction = segment.text; edit = latest }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, DS.gap)
                        }
                    }
                    Text(latest.speech ?? "").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text(latest.inputRange == nil ? "本机摘录" : "AI 摘要").font(.headline)
                    Spacer()
                    Text(latest.review.label).font(.caption)
                }
                Text(verbatim: latest.insights.summary).textSelection(.enabled)
                if !latest.insights.categories.isEmpty {
                    Text("本机分类 · " + latest.insights.categories.joined(separator: "、")).foregroundStyle(.secondary)
                }
                ForEach(latest.insights.findings.indices, id: \.self) { i in
                    let finding = latest.insights.findings[i]
                    Text(finding.kind.rawValue + " · " + finding.quote).font(.callout)
                }
                Text("来源 · 此记录第 \(latest.revision) 版\n" + latest.provider + "\n" + (latest.inputRange ?? "本机规则提取，可能有误"))
                    .font(.caption).foregroundStyle(.secondary)
                if event.isPhoto {
                    Button("修正 AI 结果") {
                        draft = latest.insights.summary
                        saveIssue = nil
                        revising = latest
                    }.disabled(record?.hasActiveJob == true)
                }
                HStack {
                    Button("确认结果") { change { try await library.journal.review(latest, as: .accepted) } }
                    Button("拒绝结果") { change { try await library.journal.review(latest, as: .rejected) } }
                }.buttonStyle(.bordered)
            }
            if !history.isEmpty {
                DisclosureGroup("历史结果 · 仅供回看") {
                    ForEach(history.reversed()) { old in
                        VStack(alignment: .leading) {
                            Text("记录 v\(old.revision) · " + old.review.label + " · " + old.created.formatted()).font(.caption)
                            Text(old.provider).font(.caption)
                            if old.photo != nil {
                                Text(old.insights.categories.map { "#" + $0 }.joined(separator: " ")).font(.caption)
                            }
                            Text(verbatim: old.insights.summary)
                            if !old.transcript.isEmpty { Text(verbatim: old.transcript).font(.caption) }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, DS.gap)
                    }
                }
            }
            if (record?.job == nil || (event.isPhoto && record?.hasActiveJob == false)) && event.canAnalyze {
                if event.isPhoto && record?.job == nil {
                    Button(record?.photo(for: event) == nil ? "本机解析" : "重新在本机解析") {
                        Task { await service.submit(event, regenerate: true) }
                    }.buttonStyle(.borderedProminent)
                } else if !event.isPhoto && (latest == nil || event.source == .audio) {
                    Button(event.source == .audio ? (latest == nil ? "在本机转录" : "重新转录原声") : "本机摘录与分类") {
                        Task { await service.submit(event, regenerate: true) }
                    }
                }
                if event.source != .audio || latest != nil {
                    Button(event.isPhoto ? "外部 AI · 手动预览并确认" : "预览并生成 AI 摘要") { send = true }.buttonStyle(.bordered)
                }
            }
            if record != nil { Button("清除整理结果与任务", role: .destructive) { erase = true } }
            if let issue { Text(issue).foregroundStyle(.red) }
            Text(event.isPhoto ? "本机解析不会外发。轻点悬浮 AI 添加要求，双击直接发送照片副本、说明和提示词，可能计费。" : "本机处理不会发送原件。外部 AI 需要逐次预览和确认。").font(.caption).foregroundStyle(.secondary)
        }.panel()
        .daymarkSheet(isPresented: $send) { SendPreview(event: event, base: latest) }
        .daymarkSheet(item: $revising) { value in
            NavigationStack {
                Form {
                    PhotoResultEditor(text: $draft, saving: saving) {
                        saving = true
                        let text = draft
                        Task {
                            defer { saving = false }
                            do {
                                try await library.journal.revisePhotoSummary(event: event, base: value, text: text)
                                await service.reload()
                                revising = nil
                            } catch { saveIssue = error.localizedDescription }
                        }
                    }
                    if let saveIssue { Text(saveIssue).foregroundStyle(.red) }
                }.pageTitle("修正 AI 结果")
                .toolbar { Button("取消") { revising = nil }.disabled(saving) }
            }
        }
        .daymarkSheet(item: $edit) { value in
            NavigationStack {
                TextEditor(text: $correction).padding()
                    .pageTitle("校正转录")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { edit = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存新版本") {
                                let selected = part, text = correction
                                edit = nil
                                change { try await library.journal.correct(value, segment: selected, text: text) }
                            }.disabled(correction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
            }
        }
        .confirmationDialog("清除全部转录、摘要和整理历史？原始记录会保留。", isPresented: $erase, titleVisibility: .visible) {
            Button("清除", role: .destructive) { change { try await service.forget(event) } }
        }
    }
    private func change(_ action: @escaping @MainActor () async throws -> Void) {
        issue = nil
        Task {
            do { try await action(); await service.reload() }
            catch { issue = error.localizedDescription }
        }
    }
}

struct JobLine: View {
    let job: ProcessingJob
    let event: LifeEvent
    @Environment(Library.self) private var library
    var body: some View {
        VStack(alignment: .leading, spacing: DS.gap) {
            HStack {
                Text(job.state.label)
                if event.source == .audio { Text("\(job.segments.count) / \(event.transcriptionCount) 段") }
                Spacer()
                if job.state == .running || job.state == .queued {
                    Button("取消") { Task { await library.service.cancel(job) } }
                } else {
                    Button("重试") { Task { await library.service.submit(event, regenerate: true) } }
                }
            }
            if let message = job.issue { Text(message).font(.caption).foregroundStyle(.secondary) }
        }.buttonStyle(.borderless)
    }
}

struct ProcessingList: View {
    @Environment(Library.self) private var library
    var body: some View {
        let items = library.events.filter { library.service.records[$0.id] != nil }
        List {
            if items.isEmpty {
                ContentUnavailableView("暂无任务", systemImage: "text.magnifyingglass",
                    description: Text("在记录详情中选择本机转录或摘录，也可在设置里开启自动整理。"))
            }
            ForEach(items) { event in
                Section {
                    NavigationLink { EventDetail(event: event) } label: {
                        VStack(alignment: .leading) {
                            Text(event.text.isEmpty ? event.source.title : event.text).lineLimit(2)
                            Text(event.occurredAt.formatted()).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let record = library.service.records[event.id] {
                        if let job = record.job { JobLine(job: job, event: event) }
                        else if let analysis = record.latest(for: event) {
                            Text("已完成 · " + analysis.review.label).foregroundStyle(.secondary)
                        } else { Text("原记录已修订，历史结果仅供回看。") }
                    }
                }
            }
        }.pageTitle("任务与结果")
    }
}
