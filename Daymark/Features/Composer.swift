import SwiftUI
import PhotosUI
import AVFoundation

struct Composer: View {
    let kind: CaptureKind
    let monologue: Bool
    private let closeEditor: (() -> Void)?
    private let captureChanged: ((Bool) -> Void)?
    @State private var cameraOpened = false
    @State private var camera: CaptureKind?
    @FocusState private var writing: Bool
    let onSaved: ((UUID) -> Void)?
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var date: Date
    @State private var note = ""
    @State private var media: VisualMedia?
    @State private var file: Data?
    @State private var name: String?
    private var isVisual: Bool { kind == .photo || kind == .camera || kind == .video }
    @State private var voice = VoiceCapture()
    @State private var mode = RecordingTrack.microphone
    private var screenMode: Bool { mode != .microphone }
    @State private var background = false
    @State private var working = false
    @State private var discard = false
    @State private var message: String?
    init(kind: CaptureKind, selectedDay: Date, monologue: Bool = false, closeEditor: (() -> Void)? = nil,
         captureChanged: ((Bool) -> Void)? = nil, onSaved: ((UUID) -> Void)? = nil) {
        self.closeEditor = closeEditor
        self.captureChanged = captureChanged
        self.onSaved = onSaved
        self.kind = kind
        self.monologue = monologue && kind == .audio
        _date = State(initialValue: Calendar.current.isDateInToday(selectedDay) ? Date() : selectedDay)
    }
    private var editorTitle: String { monologue ? "自我独白" : (isVisual ? "影像" : "记录" + kind.title) }
    private var canSave: Bool {
        switch kind {
        case .text: !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .photo, .camera, .video: media != nil
        case .file: file != nil
        case .audio: voice.state == .finished
        }
    }
    var body: some View {
        Group {
            #if os(macOS)
            desktopEditor
                .onChange(of: navigationLocked, initial: true) { _, value in captureChanged?(value) }
            #else
            NavigationStack {
                List {
                    inputs
                    Section(kind == .text ? "记录此刻" : "说明（选填）") {
                        TextField("想记住什么？", text: $note, axis: .vertical).lineLimit(5...14)
                    }
                    status
                }
                .listStyle(.plain)
                .disabled(working)
                .pageTitle(editorTitle)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { cancelButton }
                    ToolbarItem(placement: .confirmationAction) { saveButton }
                }.interactiveDismissDisabled()
            }
            #endif
        }
            .confirmationDialog("放弃未保存的内容？", isPresented: $discard, titleVisibility: .visible) {
                if voice.draft != nil {
                    Button("保留录音草稿并退出") { voice.finish(); close() }
                }
                Button("放弃", role: .destructive) {
                    voice.finish()
                    do { try voice.draft?.discard(); close() }
                    catch { message = error.localizedDescription }
                }
            }
            .onChange(of: phase) { _, value in
                #if os(macOS)
                if value != .active && kind == .audio && !screenMode && !voice.background && voice.state == .recording { voice.finish() }
                #else
                if value == .background && kind == .audio && (!voice.background || voice.state != .recording) { voice.finish() }
                #endif
            }
            #if os(iOS)
            .onChange(of: voice.state) { old, new in
                if old != .paused && new == .recording { RouteRecorder.shared.captureEvent(at: date) }
            }
            #endif
            .onDisappear { if kind == .audio { voice.finish(); library.refreshDrafts() } }

    }

    private func close() {
        if let closeEditor { closeEditor() } else { dismiss() }
    }

    private var cancelButton: some View {
        Button("取消") {
            if note.isEmpty && media == nil && file == nil && voice.state == .idle { close() }
            else { discard = true }
        }.disabled(working || voice.state == .asking || voice.state == .finalizing || (screenMode && voice.state == .recording))
    }

    private var saveButton: some View {
        Button("保存") { working = true; Task { await save() } }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).disabled(!canSave || working)
    }

    @ViewBuilder private var inputs: some View {
        if monologue { QuestionCard() } else { DatePicker("发生时间", selection: $date) }
        if isVisual {
            VisualInput(media: $media, busy: $working, issue: $message, camera: $camera, opened: $cameraOpened, openImmediately: kind == .camera,
                        saveCapture: saveCapture)
        }
        if kind == .file {
            FileInput(bytes: $file, name: $name, busy: $working, issue: $message)
        }
        if kind == .audio { recording }
    }

    @ViewBuilder private var status: some View {
        if let message { Text(message).foregroundStyle(.red) }
        if working { ProgressView("正在处理") }
    }

    #if os(macOS)
    private var navigationLocked: Bool {
        working || camera != nil || (voice.state != .idle && voice.state != .finished)
    }

    @ViewBuilder private var desktopEditor: some View {
        if let camera {
            Camera(video: camera == .video) { result in
                self.camera = nil
                switch result {
                case .captured(let value): saveCapture(value)
                case .failed(let reason): message = reason
                case .cancelled: break
                }
            }
        } else {
            VStack(alignment: .leading, spacing: DS.inset) {
                HStack {
                    Label(editorTitle, systemImage: kind.icon)
                        .font(.title2.bold())
                    Spacer()
                    cancelButton
                    saveButton.keyboardShortcut("s")
                }
                Divider()
                if kind == .text {
                    inputs.disabled(working)
                    TextEditor(text: $note)
                        .font(.title3).lineSpacing(6)
                        .scrollContentBackground(.hidden)
                        .focused($writing)
                        .overlay(alignment: .topLeading) {
                if note.isEmpty {
                                Text("想记住什么？").font(.title3).foregroundStyle(.tertiary)
                                    .padding(.leading, 5).allowsHitTesting(false)
                            }
                        }
                        .onAppear { writing = true }
                        .disabled(working)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: DS.inset) {
                            inputs
                            Divider()
                            TextField("添加说明（选填）", text: $note, axis: .vertical)
                                .textFieldStyle(.plain).font(.body).lineLimit(4...)
                        }.padding(.vertical, DS.gap)
                    }.disabled(working)
                }
                status
            }.padding(DS.inset * 2)
        }
    }
    #endif

    @ViewBuilder private var recording: some View {
        if !monologue, #available(iOS 27, macOS 15, *) {
            Picker("录音模式", selection: $mode) {
                Text("环境录音").tag(RecordingTrack.microphone)
                Text("内部声音").tag(RecordingTrack.system)
                Text("混合录音").tag(RecordingTrack.mix)
            }.pickerStyle(.segmented).disabled(voice.state != .idle)
                .onChange(of: mode) { _, _ in voice.issue = nil }
        }
        if screenMode { screenRecording } else { microphoneRecording }
    }

    private var screenRecording: some View {
        Section {
            Text(String(format: "%02d:%02d", Int(voice.seconds) / 60, Int(voice.seconds) % 60))
                .font(.largeTitle.monospacedDigit())
            switch voice.state {
            case .idle:
                #if os(macOS)
                Text(mode == .mix ? "同时录制所选应用或屏幕的声音和麦克风。建议使用耳机。" : "录制所选应用或屏幕的声音，不使用麦克风。")
                Text("仅保存声音，不保存屏幕画面。可切换至其他应用，回到此处停止。")
                #else
                Text(mode == .mix ? "请在系统选择器打开麦克风。混录后可分别回放内部声音和麦克风，建议戴耳机避免回声。" : "仅采集系统允许的应用声音，不启用麦克风。")
                Text("跨应用录制请选择整个屏幕。Daymark 只接收音频，不保存画面。")
                #endif
                #if canImport(ScreenCaptureKit)
                if #available(iOS 27, macOS 15, *) {
                    Button("选择范围并开始录音", systemImage: "waveform.circle") {
                        Task { await voice.startScreen(date: date, mixed: mode == .mix) }
                    }
                }
                #else
                Text("模拟器不支持采集，请使用 iOS 27 或更高版本的真机。").foregroundStyle(.secondary)
                #endif
            case .asking:
                ProgressView("等待系统授权")
                Button("取消录制") { voice.finish() }
            case .recording, .paused:
                Label(mode == .mix ? "正在混合录音" : "正在录制内部声音", systemImage: "record.circle.fill")
                    .foregroundStyle(.red)
                Button("停止录音", role: .destructive) { voice.finish() }
            case .finalizing:
                ProgressView("正在检查音轨并整理录音")
            case .finished:
                Label("可播放音轨 · \(voice.count) 条", systemImage: "waveform")
                Text("点保存写入时间线，可在详情中选择音轨。")
            }
            if let issue = voice.issue { Text(issue).foregroundStyle(.orange) }
        } footer: {
            Text("请先取得相关人员同意。部分应用、受保护内容和通话可能没有声音。可在系统录制指示器或返回此页停止。单次最多 60 分钟，结束后请返回保存。")
        }
    }

    private var microphoneRecording: some View {
        Section {
            Text(String(format: "%02d:%02d", Int(voice.seconds) / 60, Int(voice.seconds) % 60))
                .font(.largeTitle.monospacedDigit())
            switch voice.state {
            case .idle:
                #if os(iOS)
                Toggle("允许本次锁屏和后台录音", isOn: $background)
                #else
                HStack {
                    Picker("麦克风", selection: $voice.microphoneID) {
                        if voice.microphones.isEmpty { Text("未找到麦克风").tag("") }
                        ForEach(voice.microphones) { mic in
                            Text(mic.name + (mic.builtIn && !monologue ? " · 推荐" : "")).tag(mic.id)
                        }
                    }
                    Button { voice.refreshInputs(monologue: monologue) } label: {
                        Image(systemName: "arrow.clockwise")
                    }.help("刷新麦克风列表")
                }.onAppear { voice.refreshInputs(monologue: monologue) }
                if !monologue {
                    Text("录周围声音建议使用内置麦克风，耳机可能会削弱环境声。")
                        .font(DS.meta).foregroundStyle(.secondary)
                }
                Toggle("切换到其他应用时继续录音", isOn: $background)
                #endif
                Button("开始录音") {
                    if monologue { date = Date() }
                    Task { await voice.start(date: date, allowBackground: background, monologue: monologue) }
                }
                #if os(macOS)
                .disabled(voice.microphoneID.isEmpty)
                #endif
            case .asking: ProgressView("正在请求麦克风权限")
            case .finalizing: ProgressView("正在整理录音")
            case .recording, .paused:
                Label(voice.state == .recording ? "正在录音" : "已暂停", systemImage: "mic.fill")
                if voice.state == .recording {
                    ProgressView(value: voice.level).accessibilityLabel("麦克风电平")
                    Text(voice.inputName).font(DS.meta).foregroundStyle(.secondary)
                }
                Button(voice.state == .recording ? "暂停" : "继续") { voice.pauseOrResume() }
                Button("停止录音", role: .destructive) { voice.finish() }
            case .finished: Label("录音已停止，点击保存写入时间线", systemImage: "checkmark.circle")
            }
            #if os(macOS)
            if voice.weakInput {
                Label("最近几秒输入很弱，请检查麦克风和声源距离。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            #else
            if voice.seconds >= 2 && !voice.detectedSound {
                Text("声音很弱，请靠近麦克风说话并观察电平。").foregroundStyle(.orange)
            }
            #endif
            if voice.count > 0 {
                Text("已创建 \(voice.count) 段 · " + (voice.background ? "允许后台" : "仅前台")).font(.caption)
            }
            if let issue = voice.issue { Text(issue).foregroundStyle(.secondary) }
        } footer: {
            #if os(macOS)
            Text("请先征得在场人员同意。约每 5 分钟分段。停止后请保存。")
            #else
            Text("请先征得在场人员同意。约每 5 分钟分段，切换时可能有短暂间隔。后台录音须开启实时活动，锁屏可停止。停止后请返回保存。")
            #endif
        }
    }
    private func saveCapture(_ result: VisualMedia) {
        guard !working else { return }
        media = result
        message = nil
        working = true
        Task { await save() }
    }

    private func save() async {
        defer { working = false }
        do {
            let newID: UUID
            if kind == .audio, let draft = voice.draft {
                newID = draft.id
                let chunks = try draft.playable()
                guard !chunks.isEmpty, chunks.count == (try draft.files()).count else {
                    message = "有片段无法读取。请保留草稿并在数据页恢复可用部分。"
                    return
                }
                try await library.journal.addRecording(id: draft.id, date: date, text: monologue ? Monologue.caption(note) : note, chunks: chunks)
                try? draft.discard()
            } else {
                newID = try await library.journal.add(media?.kind ?? kind, text: note, date: date, media: media?.bytes ?? file, name: media?.name ?? name,
                    queuePhoto: library.service.photoMode != .manual)
            }
            #if os(iOS)
            if kind == .text || media?.kind == .camera { RouteRecorder.shared.captureEvent(at: date) }
            #endif
            await library.refresh()
            if let event = library.events.first(where: { $0.id == newID }) {
                await library.service.submit(event, automaticRequest: true)
            }
            onSaved?(newID)
            library.day = date
            close()
        } catch { message = "未保存。请重试。 " + error.localizedDescription }
    }
}

private struct QuestionCard: View {
    @State private var index = 0
    private let questions = Monologue.questions

    var body: some View {
        VStack(alignment: .leading, spacing: DS.inset) {
            HStack {
                Text("给未来的自己").foregroundStyle(.tint)
                Spacer()
                Text("\(index + 1) / \(questions.count)").monospacedDigit()
            }.font(.subheadline.bold())
            ProgressView(value: Double(index + 1), total: Double(questions.count))
            Text(questions[index]).font(.title2.bold())
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("上一题") { index -= 1 }.disabled(index == 0)
                Spacer()
                Button("下一题") { index += 1 }.disabled(index == questions.count - 1)
            }.buttonStyle(.bordered)
            Text("可以跳过任何问题。翻题不会打断录音，想说完时随时停止并保存。")
                .font(.footnote).foregroundStyle(.secondary)
        }.padding(.vertical, DS.gap)
    }
}
