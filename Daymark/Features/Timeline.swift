import SwiftUI
import AVFoundation
import ImageIO
import AVKit
import UniformTypeIdentifiers

extension CaptureKind: Identifiable { var id: String { rawValue } }

private enum FeedMode: String, CaseIterable {
    case latest = "动态", photos = "照片", audio = "录音"
}

struct Timeline: View {
    @Environment(\.daymarkTheme) private var theme
    @Environment(Library.self) private var library
    @Binding var capture: CaptureKind?
    @Binding var restricted: Bool
    @State private var mode = FeedMode.latest
    @State private var period = Period.day
    @State private var calendarOpen = false
    private let calendar = Calendar.current

    var body: some View {
        @Bindable var library = library
        let interval = calendar.dateInterval(of: period.component, for: library.day)
        let items = library.events.filter { event in
            guard event.routePoint == nil else { return false }
            if restricted && interval?.contains(event.occurredAt) != true { return false }
            switch mode {
            case .latest: return true
            case .photos: return event.isPhoto
            case .audio: return event.source == .audio
            }
        }
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: DS.gap / 2) {
                    HStack(spacing: 7) {
                        Image(systemName: "bookmark.fill").foregroundStyle(theme.swatch)
                            .font(.title2).rotationEffect(.degrees(10))
                        Text("Daymark").font(.system(.title, design: .rounded, weight: .black))
                            .tracking(-1.2)
                    }.accessibilityElement(children: .combine)
                    Spacer()
                    Button { calendarOpen = true } label: {
                        Image(systemName: "calendar").foregroundStyle(restricted ? theme.accent : Color.primary)
                            .frame(width: DS.control, height: DS.control)
                    }.accessibilityLabel("按日期浏览")
                    Button { capture = .photo } label: {
                        Image(systemName: "camera").frame(width: DS.control, height: DS.control)
                    }.accessibilityLabel("影像")
                }.font(.title2).buttonStyle(.plain).padding(.leading, DS.inset)
                    .padding(.trailing, DS.gap).padding(.vertical, 4)

                HStack(spacing: 0) {
                    ForEach(FeedMode.allCases, id: \.self) { item in
                        Button { mode = item } label: {
                            Text(item.rawValue).font(.body.weight(mode == item ? .bold : .medium))
                                .foregroundStyle(mode == item ? Color.primary : Color.secondary)
                                .frame(minHeight: DS.control)
                                .overlay(alignment: .bottom) {
                                    Capsule().fill(mode == item ? theme.swatch : .clear).frame(height: 3)
                                }
                                .frame(maxWidth: .infinity).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(mode == item ? .isSelected : [])
                    }
                }
                Divider()
                if restricted {
                    HStack(spacing: DS.gap) {
                        step(-1)
                        Button { calendarOpen = true } label: {
                            Text(library.day.formatted(date: .abbreviated, time: .omitted) + " · " + period.rawValue)
                                .font(.subheadline.bold())
                        }
                        step(1)
                        Spacer()
                        Button("全部") { restricted = false; library.day = Date() }.font(.subheadline)
                    }.padding(.horizontal, DS.inset).background(DS.surface)
                }
                ScrollView {
                    if !restricted && mode == .latest { RouteRecap() }
                    if items.isEmpty {
                        VStack(spacing: DS.inset) {
                            Image(systemName: mode == .photos ? "photo.on.rectangle" : mode == .audio ? "waveform" : "square.and.pencil")
                                .font(.largeTitle).foregroundStyle(theme.accent)
                                .frame(width: 76, height: 76).background(theme.accent.opacity(0.09), in: Circle())
                            Text(restricted ? "这段时间没有匹配的记录" : mode == .latest ? "从这一刻开始" : "还没有" + mode.rawValue)
                                .font(.title3.bold())
                            Button(mode == .photos ? "添加照片" : mode == .audio ? "录一段声音" : "写下此刻") {
                                capture = mode == .photos ? .photo : mode == .audio ? .audio : .text
                            }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                        }.padding(.top, DS.control * 2).frame(maxWidth: .infinity)
                    } else if mode == .photos {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                            ForEach(items) { event in
                                NavigationLink(value: event.id) {
                                    FeedPhoto(event: event, square: true)
                                }.buttonStyle(.plain).accessibilityLabel(event.text.isEmpty ? "查看照片" : event.text)
                            }
                        }
                    } else {
                        LazyVStack(spacing: 0) { EventLinks(items: items) }
                            #if os(macOS)
                            .frame(maxWidth: 710).frame(maxWidth: .infinity)
                            #endif
                    }
                }.id(mode.rawValue + (restricted ? period.rawValue + String(library.day.timeIntervalSince1970) : ""))
                    .clipped()
            }
            .hidePhoneBar()
            .navigationDestination(for: UUID.self) { id in
                if let event = library.events.first(where: { $0.id == id }) { EventDetail(event: event) }
                else { MissingPost() }
            }
            .daymarkSheet(isPresented: $calendarOpen) {
                DateFilter(day: library.day, period: period) { date, range in
                    library.day = date
                    period = range
                    restricted = true
                }
            }
        }
    }

    private func step(_ offset: Int) -> some View {
        Button {
            library.day = calendar.date(byAdding: period.component, value: offset, to: library.day) ?? library.day
        } label: {
            Image(systemName: offset < 0 ? "chevron.left" : "chevron.right")
                .frame(width: DS.control, height: DS.control)
        }.accessibilityLabel((offset < 0 ? "上一" : "下一") + period.rawValue)
    }
}

private struct DateFilter: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Library.self) private var library
    @State var day: Date
    @State var period: Period
    let apply: (Date, Period) -> Void
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DS.inset) {
                    Picker("时间范围", selection: $period) {
                        ForEach(Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    DatePicker("记录日期", selection: $day, displayedComponents: .date).datePickerStyle(.graphical)
                    if period != .day {
                        CalendarStrip(dates: period.days(containing: day), events: library.events.filter { $0.routePoint == nil }) {
                            day = $0; period = .day
                        }
                    }
                    Button("回到今天") { apply(Date(), .day); dismiss() }
                }.padding(DS.inset)
            }.pageTitle("按日期浏览")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("查看") { apply(day, period); dismiss() } }
                }
        }
    }
}

struct Memories: View {
    @Environment(\.daymarkTheme) private var theme
    @Environment(Library.self) private var library
    @State private var query = ""
    @State private var filter: CaptureKind?
    var body: some View {
        let results = library.events.filter { event in
            guard event.routePoint == nil else { return false }
            guard filter == nil || event.source == filter || (filter == .photo && event.isPhoto) else { return false }
            if query.isEmpty || event.searchableText.localizedStandardContains(query) { return true }
            if let photo = library.service.records[event.id]?.visiblePhoto(for: event),
               photo.searchable.localizedStandardContains(query.trimmingCharacters(in: CharacterSet(charactersIn: "#"))) { return true }
            guard let result = library.service.records[event.id]?.latest(for: event), result.review != .rejected else { return false }
            return result.searchable.localizedStandardContains(query)
        }
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: DS.gap) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索记忆、转录和摘要", text: $query).submitLabel(.search)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .foregroundStyle(.secondary).accessibilityLabel("清空搜索")
                    }
                }.padding(.horizontal, DS.inset).frame(minHeight: DS.control)
                    .background(DS.surface, in: Capsule()).padding(.horizontal, DS.inset).padding(.top, DS.gap)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: DS.feedGap) {
                        #if os(iOS)
                        NavigationLink { HealthPage() } label: {
                            Label("每日健康", systemImage: "heart.text.square").font(.subheadline.bold())
                                .padding(.horizontal, DS.gap).padding(.vertical, DS.feedGap)
                                .background(theme.accent.opacity(0.09), in: Capsule())
                        }
                        #endif
                        NavigationLink { DailyRoute() } label: {
                            Label("每日轨迹", systemImage: "map").font(.subheadline.bold())
                                .padding(.horizontal, DS.gap).padding(.vertical, DS.feedGap)
                                .background(theme.accent.opacity(0.09), in: Capsule())
                        }
                        NavigationLink { TagOverview() } label: {
                            Label("标签", systemImage: "number").font(.subheadline.bold())
                                .padding(.horizontal, DS.gap).padding(.vertical, DS.feedGap)
                                .background(theme.accent.opacity(0.09), in: Capsule())
                        }
                        chip(nil)
                        ForEach(CaptureKind.allCases) { kind in chip(kind) }
                    }.padding(.horizontal, DS.inset)
                }.padding(.vertical, DS.gap)
                Divider()
                ScrollView {
                    if results.isEmpty {
                        ContentUnavailableView("没有匹配的记录", systemImage: "magnifyingglass",
                                               description: Text("试试其他关键词或记录类型。"))
                    } else { LazyVStack(spacing: 0) { EventLinks(items: results) } }
                }.scrollDismissesKeyboard(.interactively).clipped().id(filter)
            }.hidePhoneBar()
            .navigationDestination(for: UUID.self) { id in
                if let event = library.events.first(where: { $0.id == id }) { EventDetail(event: event) }
                else { MissingPost() }
            }
        }
    }
    private func chip(_ kind: CaptureKind?) -> some View {
        Button { filter = kind } label: {
            Text(kind?.title ?? "全部").font(.subheadline.weight(.medium))
                .padding(.horizontal, 15).padding(.vertical, 8)
                .foregroundStyle(filter == kind ? Color.daymarkBackground : Color.primary)
                .background(filter == kind ? Color.primary : DS.surface, in: Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(filter == kind ? .isSelected : [])
    }
}

struct EventLinks: View {
    let items: [LifeEvent]
    var body: some View {
        ForEach(items) { event in
            FeedPost(event: event)
            Divider()
        }
    }
}

struct FeedPhoto: View {
    @Environment(Library.self) private var library
    let event: LifeEvent
    let square: Bool
    @State private var photo: CGImage?
    @State private var failed = false
    #if os(macOS)
    @State private var thumbnailSize = CGSize(width: 264, height: 198)
    #endif

    private var pixelLimit: Int {
        #if os(macOS)
        square ? 480 : 560
        #else
        square ? 480 : 1200
        #endif
    }

    @ViewBuilder private var canvas: some View {
        #if os(macOS)
        if square {
            Rectangle().fill(DS.surface).aspectRatio(1, contentMode: .fit)
        } else {
            Rectangle().fill(DS.surface)
                .aspectRatio(thumbnailSize.width / thumbnailSize.height, contentMode: .fit)
                .frame(maxWidth: thumbnailSize.width, maxHeight: thumbnailSize.height)
        }
        #else
        Rectangle().fill(DS.surface).aspectRatio(square ? 1 : 1.32, contentMode: .fit)
        #endif
    }

    var body: some View {
        canvas
            .overlay {
                if let photo {
                    Image(decorative: photo, scale: 1).resizable().scaledToFill()
                } else if failed { Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary) }
                else { ProgressView() }
            }.clipped()
            .task(id: event.id) {
                guard photo == nil else { return }
                do {
                    let value = try await library.journal.feedThumbnail(event, maxSize: pixelLimit)
                    try Task.checkCancellation()
                    #if os(macOS)
                    if !square {
                        let size = CGSize(width: value.width, height: value.height)
                        let scale = min(1, 280 / size.width, 200 / size.height)
                        thumbnailSize = CGSize(width: size.width * scale, height: size.height * scale)
                    }
                    #endif
                    photo = value
                } catch { if !Task.isCancelled { failed = true } }
            }.onDisappear { photo = nil }
    }
}

private struct FeedPost: View {
    @Environment(\.daymarkTheme) private var theme
    @Environment(Library.self) private var library
    let event: LifeEvent
    @State private var editing = false
    private var stamp: String {
        let day = event.occurredAt
        let label = Calendar.current.isDateInToday(day) ? "今天" : Calendar.current.isDateInYesterday(day) ? "昨天" :
            day.formatted(date: .abbreviated, time: .omitted)
        return label + " · " + day.formatted(date: .omitted, time: .shortened)
    }
    var body: some View {
        HStack(alignment: .top, spacing: DS.gap) {
            EventBadge(event: event).padding(.top, 3)
            VStack(alignment: .leading, spacing: DS.feedGap) {
                HStack(spacing: DS.feedGap) {
                    Text(event.displayTitle).font(.headline).lineLimit(1)
                    Text(stamp).font(.footnote).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Menu {
                        NavigationLink(value: event.id) { Label("查看详情", systemImage: "doc.text") }
                        if !event.isStructured {
                            Button("编辑记录", systemImage: "pencil") { editing = true }
                        }
                        if !event.text.isEmpty {
                            Button("复制文字", systemImage: "doc.on.doc") {
                                #if os(macOS)
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(event.text, forType: .string)
                                #else
                                UIPasteboard.general.setItems(
                                    [[UTType.utf8PlainText.identifier: event.text]], options: [.localOnly: true])
                                #endif
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis").font(.headline).foregroundStyle(Color.secondary)
                            .frame(width: 34, height: 30).contentShape(Rectangle())
                    }
                    #if os(macOS)
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    #endif
                    .tint(.secondary).accessibilityLabel("记录操作")
                }
                NavigationLink(value: event.id) {
                    VStack(alignment: .leading, spacing: DS.gap) {
                        if !event.text.isEmpty {
                            Text(verbatim: event.text).lineSpacing(4).lineLimit(7).fixedSize(horizontal: false, vertical: true)
                        }
                        if event.isPhoto {
                            FeedPhoto(event: event, square: false).clipShape(RoundedRectangle(cornerRadius: DS.thumbnailRadius))
                            if let result = library.service.records[event.id]?.visiblePhoto(for: event) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("本机补充 · " + result.review.label).font(DS.meta).foregroundStyle(.secondary)
                                    Text(verbatim: result.insights.summary).font(.subheadline).lineLimit(3)
                                    if !result.insights.categories.isEmpty {
                                        Text(verbatim: result.insights.categories.map { "#" + $0 }.joined(separator: "  "))
                                            .font(.footnote.weight(.medium)).foregroundStyle(theme.accent).lineLimit(2)
                                    }
                                }
                            } else if let job = library.service.records[event.id]?.job {
                                Text("本机解析 · " + job.state.label).font(DS.meta).foregroundStyle(.secondary)
                            }
                        } else if event.source == .audio {
                            HStack(spacing: DS.gap) {
                                Image(systemName: "waveform.circle.fill").font(.title).foregroundStyle(theme.accent)
                                Text("听录音").font(.subheadline.bold())
                                Spacer()
                                if let parts = event.parts {
                                    let seconds = Int(parts.prefix(event.transcriptionCount).reduce(0) { $0 + $1.duration })
                                    Text(String(format: "%02d:%02d", seconds / 60, seconds % 60)).monospacedDigit()
                                }
                                Image(systemName: "chevron.right").font(DS.meta)
                            }.padding(DS.gap).background(theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: DS.radius))
                            if let result = library.service.records[event.id]?.latest(for: event),
                               result.review != .rejected, !result.transcript.isEmpty {
                                Text(result.transcript).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                            }
                        } else if event.source == .file || event.source == .video {
                            Label(event.attachmentName ?? event.source.title, systemImage: event.source.icon)
                                .lineLimit(1).padding(DS.gap).background(DS.surface, in: RoundedRectangle(cornerRadius: DS.gap))
                        } else if event.text.isEmpty { Text("查看详情").foregroundStyle(theme.accent) }
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        .multilineTextAlignment(.leading)
                }.buttonStyle(.plain)
            }
        }.padding(.horizontal, DS.inset).padding(.top, DS.gap).padding(.bottom, DS.inset)
            .daymarkSheet(isPresented: $editing) { RevisionEditor(event: event) }

    }
}

private struct MissingPost: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View { Color.clear.onAppear { dismiss() } }
}

private extension Journal {
    func feedThumbnail(_ event: LifeEvent, maxSize: Int) throws -> CGImage {
        try Task.checkCancellation()
        let data = try original(event)
        try Task.checkCancellation()
        guard let value = thumbnail(data, maxSize: maxSize) else { throw JournalError.invalid }
        return value
    }
}

func previewImage(_ data: Data) -> Image? {
    thumbnail(data, maxSize: 1600).map { Image(decorative: $0, scale: 1) }
}

private func thumbnail(_ data: Data, maxSize: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize
          ] as CFDictionary) else { return nil }
    return image
}

struct EventDetail: View {
    let event: LifeEvent
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        if let current = library.events.first(where: { $0.id == event.id }) {
            CurrentDetail(event: current)
        } else { Color.clear.onAppear { dismiss() } }
    }
}

private struct CurrentDetail: View {
    let event: LifeEvent
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var image: CGImage?
    #if os(macOS)
    @State private var viewport = CGSize.zero
    @State private var viewingPhoto = false
    #endif
    @State private var player: AVAudioPlayer?
    #if os(macOS)
    @State private var boosted = false
    @State private var preparingBoost = false
    @State private var boostWarning: String?
    #endif
    @State private var video: AVPlayer?
    @State private var document: AttachmentDocument?
    @State private var exporting = false
    @State private var editing = false
    private func play(_ player: AVAudioPlayer) {
        guard VoiceCapture.active == nil else { errorText = "请先停止录音再播放。"; return }
        do {
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            #endif
            guard player.prepareToPlay(), player.play() else { throw JournalError.invalid }
            errorText = nil
            #if os(iOS)
            errorText = session.outputVolume == 0 ? "媒体音量为零，请调高音量。" : nil
            #endif
        } catch {
            errorText = "无法播放，请检查音频输出或重试。" + error.localizedDescription
        }
    }
    private func loadPart() async {
        player?.stop()
        player = nil
        errorText = nil
        #if os(macOS)
        preparingBoost = boosted
        if boosted { boostWarning = nil }
        if boosted {
            do {
                let url = try await library.journal.verifiedAudioURL(event, part: part)
                let preview = try await ListeningBoost.preview(url)
                try Task.checkCancellation()
                player = try AVAudioPlayer(data: preview)
                preparingBoost = false
            } catch {
                guard !Task.isCancelled else { return }
                preparingBoost = false
                boosted = false
                boostWarning = "此片段过长或无法增强，已切回原声。"
            }
            return
        }
        #endif
        guard event.source != .text else { return }
        do {
            let data = try await library.journal.original(event, part: part)
            try Task.checkCancellation()
            if event.source == .video {
                let url = try await library.journal.videoURL(event)
                video = AVPlayer(url: url)
            }
            if event.source == .file || event.source == .video { document = AttachmentDocument(data: data) }
            else if event.source == .audio { player = try AVAudioPlayer(data: data) }
            else {
                image = thumbnail(data, maxSize: 1600)
                if image == nil { throw JournalError.invalid }
            }
        } catch { if !Task.isCancelled { errorText = error.localizedDescription } }
    }
    @State private var part = 0
    @State private var deleting = false
    @State private var errorText: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.inset) {
                Text(event.occurredAt.formatted()).font(DS.title)
                if let point = RoutePoint.nearest(to: event.occurredAt, in: library.events.compactMap(\.routePoint).reversed()) {
                    NavigationLink { DailyRoute(day: point.day, initial: point.id) } label: {
                        Label("查看附近足迹 · 按时间推测", systemImage: "map")
                    }
                }
                if let image {
                    #if os(macOS)
                    let bounds = CGSize(width: viewport.width - 2 * DS.inset, height: viewport.height - 144)
                    let size = PhotoLayout.fit(CGSize(width: image.width, height: image.height), in: bounds)
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .frame(width: size.width, height: size.height)
                        .clipShape(RoundedRectangle(cornerRadius: DS.thumbnailRadius))
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { viewingPhoto = true }
                        .help("双击查看大图")
                        .accessibilityLabel("记录照片")
                        .accessibilityAction(named: "查看大图") { viewingPhoto = true }
                        .frame(maxWidth: .infinity)
                        .sheet(isPresented: $viewingPhoto) {
                            PhotoViewer(event: event, preview: image)
                                .presentationSizing(.fitted)
                        }
                    #else
                    Image(decorative: image, scale: 1).resizable().scaledToFit().accessibilityLabel("记录照片")
                    #endif
                }
                if let video { VideoPlayer(player: video).aspectRatio(16/9, contentMode: .fit) }
                if let document {
                    Label(event.attachmentName ?? event.source.title, systemImage: event.source.icon)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(document.data.count), countStyle: .file))
                    Button("另存原件") { exporting = true }
                }
                if let parts = event.parts {
                    Picker(event.hasTracks ? "播放音轨" : "录音片段", selection: $part) {
                        ForEach(parts.indices, id: \.self) { i in
                            Text(parts[i].track?.title ?? "第 \(i + 1) / \(parts.count) 段").tag(i)
                        }
                    }.pickerStyle(.menu)
                }
                if let player {
                    HStack {
                        Button("播放") { play(player) }
                        Button("暂停") { player.pause() }
                        Button("重播") { player.currentTime = 0; play(player) }

                    }.buttonStyle(.bordered)
                    #if os(macOS)
                    Toggle("回放增强 · 仅本次收听", isOn: $boosted)
                        .help("增强较轻的声音并限制峰值，原始录音保持不变。切换后请重新点击播放。")
                    #endif
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        ProgressView(value: min(player.currentTime, player.duration), total: player.duration)
                        Text(String(format: "%.1f / %.1f 秒", player.currentTime, player.duration))
                            .font(DS.meta.monospacedDigit())
                    }
                }
                #if os(macOS)
                if let boostWarning { Text(boostWarning).foregroundStyle(.secondary) }
                if preparingBoost { ProgressView("正在增强回放") }
                #endif
                if !event.text.isEmpty { Text(event.text).textSelection(.enabled) }
                Text("来源 · \(event.source.title)\n保存于 \(event.createdAt.formatted())")
                    .font(DS.meta).foregroundStyle(.secondary)
                LifeContext(event: event)
                if !event.isCooking && (event.isPhoto || event.canAnalyze || library.service.records[event.id] != nil) {
                    AnalysisPanel(event: event, part: $part)
                }
                if !event.isStructured { Button("修正内容或时间") { editing = true } }
                if let history = event.history {
                    DisclosureGroup("历史版本（" + String(history.count) + "）") {
                        ForEach(history.indices.reversed(), id: \.self) { index in
                            let old = history[index]
                            VStack(alignment: .leading) {
                                Text(old.occurredAt.formatted()).font(.headline)
                                Text(old.text).textSelection(.enabled)
                                Text("修订于 " + old.replacedAt.formatted()).font(.caption)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical)
                        }
                    }
                }
                if let errorText { Text(errorText).foregroundStyle(.red) }
                Button("删除记录", role: .destructive) { deleting = true }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(DS.inset)
        }
        #if os(macOS)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewport = $0 }
        #endif
        .overlay { if event.isPhoto && !event.isCooking { PhotoAssistant(event: event).id(event.revision) } }
        .pageTitle(event.displayTitle)
        .fileExporter(isPresented: $exporting, document: document, contentType: .data,
                      defaultFilename: event.attachmentName ?? event.filename) { result in
            if case .failure(let error) = result { errorText = error.localizedDescription }
        }
        .daymarkSheet(isPresented: $editing) { RevisionEditor(event: event) }
        #if os(macOS)
        .onChange(of: part) { boostWarning = nil }
        .task(id: "\(part)-\(boosted)") { await loadPart() }
        #else
        .task(id: part) { await loadPart() }
        #endif
        .onDisappear {
            player?.stop()
            video?.pause()
            if player != nil && VoiceCapture.active == nil {
                #if os(iOS)
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                #endif
            }
        }
        .onChange(of: phase) { _, phase in if phase != .active { player?.pause(); video?.pause() } }
        .onChange(of: library.events) { _, events in
            if !events.contains(where: { $0.id == event.id }) { player?.stop(); image = nil; player = nil }
        }
        .confirmationDialog(event.deletePrompt, isPresented: $deleting, titleVisibility: .visible) {
            Button("永久删除", role: .destructive) {
                player?.stop()
                Task {
                    do { try await library.remove([event.id]) }
                    catch { errorText = error.localizedDescription }
                }
            }
        }
    }
}

private struct RevisionEditor: View {
    let event: LifeEvent
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var note: String
    @State private var date: Date
    @State private var issue: String?
    @State private var saving = false
    init(event: LifeEvent) {
        self.event = event
        _note = State(initialValue: event.text)
        _date = State(initialValue: event.occurredAt)
    }
    var body: some View {
        NavigationStack {
            Form {
                DatePicker("发生时间", selection: $date)
                TextField("正文或说明", text: $note, axis: .vertical).lineLimit(4...14)
                Text("原内容会保留在历史版本中。不会更改照片或录音。").font(.caption)
                if let issue { Text(issue).foregroundStyle(.red) }
            }.pageTitle("修正记录")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        saving = true
                        Task {
                            do {
                                try await library.journal.revise(event, text: note, date: date)
                                library.day = date
                                dismiss()
                                await library.refresh()
                                if event.isPhoto, let updated = library.events.first(where: { $0.id == event.id }) {
                                    await library.service.submit(updated, automaticRequest: true)
                                }
                            } catch { issue = error.localizedDescription; saving = false }
                        }
                    }.disabled(saving || (event.source == .text && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }
        }
    }
}

#if os(macOS)
private struct PhotoViewer: View {
    let event: LifeEvent
    let preview: CGImage
    @Environment(Library.self) private var library
    @Environment(Privacy.self) private var privacy
    @Environment(\.dismiss) private var dismiss
    @State private var detail: CGImage?
    @State private var failed = false
    @State private var zoom: CGFloat = 1

    var body: some View {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1120, height: 760)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { dismiss() } label: {
                    Label("关闭", systemImage: "xmark").labelStyle(.titleAndIcon)
                }
                .controlSize(.large).fixedSize().layoutPriority(2)
                .keyboardShortcut(.cancelAction).help("关闭大图 (Esc)")
                Divider().frame(height: 18)
                Text(event.occurredAt.formatted()).font(.headline).lineLimit(1)
                if failed { Text("仅显示预览").foregroundStyle(.secondary) }
                Spacer()
                Button { zoom = max(1, zoom / 1.5) } label: { Image(systemName: "minus.magnifyingglass") }
                    .disabled(zoom <= 1).help("缩小")
                Button("适应窗口") { zoom = 1 }.disabled(zoom == 1)
                Button { zoom = min(8, zoom * 1.5) } label: { Image(systemName: "plus.magnifyingglass") }
                    .disabled(zoom >= 8).help("放大")
            }.padding(14).fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            Divider()
            GeometryReader { proxy in
                let photo = detail ?? preview
                let size = PhotoLayout.fit(CGSize(width: photo.width, height: photo.height), in: proxy.size)
                ScrollView([.horizontal, .vertical]) {
                    Image(decorative: photo, scale: 1).resizable().scaledToFit()
                        .frame(width: size.width * zoom, height: size.height * zoom)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { zoom = zoom == 1 ? 2 : 1 }
                        .accessibilityLabel("记录照片大图")
                        .frame(minWidth: proxy.size.width, minHeight: proxy.size.height)
                }
                .defaultScrollAnchor(.center)
            }.clipped().padding(12).background(Color.primary.opacity(0.04))
        }
        .frame(minWidth: 420, idealWidth: min(1280, screen.width * 0.84), maxWidth: .infinity,
               minHeight: 300, idealHeight: min(960, screen.height * 0.82), maxHeight: .infinity)
        .modifier(PrivacyCover(privacy: privacy))
        .task(id: event.id) {
            do {
                let larger = try await library.journal.feedThumbnail(event, maxSize: 4096)
                try Task.checkCancellation()
                detail = larger
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}
#endif
