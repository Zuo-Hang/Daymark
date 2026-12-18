import SwiftUI
import AVFoundation
#if os(iOS)
import ActivityKit
#endif

@MainActor @Observable final class VoiceCapture {
    enum State { case idle, asking, recording, paused, finalizing, finished }
    static weak var active: VoiceCapture?
    private(set) var state = State.idle {
        didSet {
            #if os(macOS)
            RecordingStatus.shared.update(self)
            #endif
        }
    }
    var issue: String?
    var seconds: TimeInterval = 0
    private(set) var count = 0
    private(set) var level = 0.0
    private(set) var detectedSound = false
    private(set) var inputName = ""
    private var elapsed: TimeInterval = 0
    private var device: AVAudioRecorder?
    private(set) var draft: AudioDraft?
    private var timer: Task<Void,Never>?
    private(set) var background = false
    #if os(iOS)
    private var activity: Activity<RecordingAttributes>?
    private var interruption: NSObjectProtocol?
    #endif

    private var stopScreen: (() -> Void)?

    @available(iOS 27.0, macOS 15.0, *)
    func startScreen(date: Date, mixed: Bool) async {
        guard state == .idle, Self.active == nil else { return }
        issue = nil
        seconds = 0
        state = .asking
        Self.active = self
        #if canImport(ScreenCaptureKit)
        let session = ScreenAudio(voice: self, mixed: mixed, date: date)
        stopScreen = { session.stop() }
        await session.present()
        #else
        screenFinished("此运行环境不支持内部声音采集，请在 iOS 27 真机上使用。")
        #endif
    }

    func attach(_ newDraft: AudioDraft) { draft = newDraft }

    func screenStarted() {
        state = .recording
        background = true
        let began = ProcessInfo.processInfo.systemUptime
        timer = Task { [weak self] in
            while !Task.isCancelled {
                let duration = ProcessInfo.processInfo.systemUptime - began
                self?.seconds = duration
                // Leave headroom below the journal's 100 MB per-file limit.
                if duration >= 3600 { self?.finish(); return }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func screenFinishing() {
        state = .finalizing
        timer?.cancel()
        timer = nil
    }

    func screenFinished(_ warning: String) {
        stopScreen = nil
        background = false
        Self.active = nil
        issue = warning.isEmpty ? nil : warning
        count = (try? draft?.playable().count) ?? 0
        state = count > 0 ? .finished : .idle
        if count == 0 {
            if let draft, (try? draft.files().isEmpty) == true { try? draft.discard() }
            draft = nil
        }
    }

    func start(date: Date, allowBackground: Bool, monologue: Bool = false) async {
        guard state == .idle, Self.active == nil else { return }
        state = .asking
        Self.active = self
        issue = nil
        do {
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard state == .asking else { return }
            guard allowed else {
                finish()
                issue = "麦克风未授权，请在系统设置中开启。"
                return
            }
            #if os(macOS)
            inputName = AVCaptureDevice.default(for: .audio)?.localizedName ?? "默认麦克风"
            self.background = allowBackground
            #else
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            guard session.isInputAvailable else {
                finish()
                issue = "没有可用的音频输入，请检查麦克风或断开外接设备后重试。"
                return
            }
            inputName = session.currentRoute.inputs.first?.portName ?? "麦克风"
            interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                object: session, queue: .main) { [weak self] note in
                guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      type == AVAudioSession.InterruptionType.began.rawValue else { return }
                Task { @MainActor in self?.stopForInterruption() }
            }
            #endif
            let created = try AudioDraft.create(date: date, monologue: monologue)
            draft = created
            try nextPart()
            #if os(iOS)
            if allowBackground {
                let attributes = RecordingAttributes(sessionID: created.id.uuidString)
                let content = ActivityContent(state: RecordingAttributes.ContentState(start: Date()), staleDate: nil)
                activity = try? Activity.request(attributes: attributes, content: content, pushType: nil)
                background = activity != nil
                if !background { issue = "实时活动不可用，本次仅在前台录音。" }
            }
            #endif
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    self?.tick()
                }
            }
        } catch {
            finish()
            issue = "录音未能启动。请检查权限和存储空间。"
        }
    }
    private func nextPart() throws {
        guard let draft else { throw JournalError.missing }
        let file = draft.folder.appendingPathComponent(String(format: "%08d.m4a", count))
        if let free = try FileManager.default.attributesOfFileSystem(forPath: draft.folder.path)[.systemFreeSize] as? NSNumber,
           free.int64Value < 32_000_000 { throw JournalError.missing }
        let recorder = try AVAudioRecorder(url: file, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000
        ])
        recorder.isMeteringEnabled = true
        guard recorder.prepareToRecord(), recorder.record() else { throw JournalError.missing }
        device = recorder
        count += 1
        state = .recording
    }
    private func seal() {
        guard let device else { return }
        elapsed = max(seconds, elapsed + device.currentTime)
        seconds = elapsed
        device.stop()
        self.device = nil
    }
    private func tick() {
        guard state == .recording else { return }
        guard let device, device.isRecording else { stopForInterruption(); return }
        #if os(iOS)
        if let activity, activity.activityState != .active { stopForInterruption(); return }
        #endif
        device.updateMeters()
        level = min(1, max(0, (Double(device.averagePower(forChannel: 0)) + 60) / 60))
        if device.peakPower(forChannel: 0) > -55 { detectedSound = true }
        seconds = elapsed + device.currentTime
        if device.currentTime >= 300 {
            seal()
            do { try nextPart() } catch { stopForInterruption() }
        }
    }
    func pauseOrResume() {
        if state == .recording {
            seal()
            state = .paused
            #if os(iOS)
            endActivity()
            #endif
        } else if state == .paused {
            do {
                try nextPart()
                #if os(iOS)
                if background, let draft {
                    activity = try? Activity.request(attributes: RecordingAttributes(sessionID: draft.id.uuidString),
                        content: ActivityContent(state: .init(start: Date().addingTimeInterval(-elapsed)), staleDate: nil), pushType: nil)
                    background = activity != nil
                    if !background { issue = "实时活动不可用，本次仅在前台录音。" }
                }
                #endif
            } catch { stopForInterruption() }
        }
    }
    private func stopForInterruption() {
        guard state == .recording || state == .paused else { return }
        finish()
        issue = "会话已中断，请保存可用片段。"
    }
    #if os(iOS)
    private func endActivity() {
        if let activity { Task { await activity.end(nil, dismissalPolicy: .immediate) } }
        activity = nil
    }
    #endif
    func finish() {
        guard Self.active === self else { return }
        if let stopScreen { stopScreen(); return }
        timer?.cancel()
        timer = nil
        seal()
        state = count == 0 ? .idle : .finished
        if count == 0 { try? draft?.discard(); draft = nil }
        Self.active = nil
        #if os(iOS)
        endActivity()
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}
