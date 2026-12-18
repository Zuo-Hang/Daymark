#if canImport(ScreenCaptureKit)
import AVFoundation
import ScreenCaptureKit
#if os(iOS)
import UIKit
#endif

@available(iOS 27.0, macOS 15.0, *)
private final class ScreenSamples: NSObject, SCStreamOutput {
    let queue = DispatchQueue(label: "Daymark.audio.sources")
    let system: AudioLane
    let mic: AudioLane?
    let folder: URL
    private var closed = false
    let failure: @MainActor () -> Void

    init(folder: URL, mixed: Bool, failure: @escaping @MainActor () -> Void) {
        self.folder = folder
        self.system = AudioLane(folder: folder, track: .system)
        self.mic = mixed ? AudioLane(folder: folder, track: .microphone) : nil
        self.failure = failure
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !closed, sample.numSamples > 0 else { return }
        do {
            switch type {
            case .audio: try system.append(sample)
            case .microphone: try mic?.append(sample)
            default: break
            }
        } catch {
            closed = true
            Task { @MainActor in failure() }
        }
    }

    func finalize() async -> String? {
        // Drain all queued callbacks before handing the writers over to the exporter.
        queue.sync { closed = true }
        let hasSystem = await system.finish()
        guard let mic else { return hasSystem ? nil : "未检测到内部声音。请检查播放状态或应用的录制限制。" }
        let hasMic = await mic.finish()
        guard hasSystem || hasMic else { return "两路均未检测到声音，请检查系统授权和播放状态。" }
        guard hasSystem, let a = system.start else { return "未检测到内部声音，只有麦克风有声。未生成混音。" }
        guard hasMic, let b = mic.start else { return "未检测到麦克风声音，只有内部音轨有声。未生成混音。" }
        do {
            try await AudioLane.mix([(system.url, a), (mic.url, b)], in: folder)
            return nil
        } catch { return "混音生成失败，可保留各来源音轨。" }
    }
}

@available(iOS 27.0, macOS 15.0, *)
@MainActor final class ScreenAudio: NSObject, SCContentSharingPickerObserver, SCStreamDelegate {
    private let picker = SCContentSharingPicker.shared
    private var stream: SCStream?
    private var samples: ScreenSamples?
    private weak var voice: VoiceCapture?
    private let mixed: Bool
    private let date: Date
    private var stopping = false
    private var starting = false
    private var pendingReason: String?

    init(voice: VoiceCapture, mixed: Bool, date: Date) {
        self.voice = voice
        self.mixed = mixed
        self.date = date
    }

    func present() async {
        if mixed {
            let granted = await AVAudioApplication.requestRecordPermission()
            guard !stopping else { return }
            guard granted else { stop("混合录音需要麦克风授权。"); return }
        }
        #if os(iOS)
        guard picker.isAvailable else { stop("当前设备或系统状态不支持屏幕音频采集。"); return }
        var options = SCContentSharingPickerConfiguration()
        options.showsMicrophoneControl = mixed
        options.showsCameraControl = false
        #else
        var options = SCContentSharingPickerConfiguration()
        options.allowedPickerModes = [.singleDisplay, .singleApplication]
        #endif
        picker.defaultConfiguration = options
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in if self.stream == nil { self.stop("已取消授权。") } }
    }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in self.stop("无法打开系统选择器，请结束其他屏幕录制后重试。") }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in
            if self.stream == nil { await self.begin(filter) }
            else { self.stop("采集范围已更改，请重新授权录制。") }
        }
    }
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in self.stop("系统已结束录制。") }
    }

    private func begin(_ filter: SCContentFilter) async {
        guard !stopping, let voice else { return }
        #if os(iOS)
        guard !mixed || filter.isMicrophoneEnabled else {
            stop("未开始录音。请在系统选择器中打开麦克风再开始混录。")
            return
        }
        #endif
        do {
            let draft = try AudioDraft.create(date: date)
            voice.attach(draft)
            let output = ScreenSamples(folder: draft.folder, mixed: mixed) { [weak self] in
                self?.stop("音频写入中断，请检查剩余空间和可用音轨。")
            }
            samples = output
            let config = SCStreamConfiguration()
            config.capturesAudio = true
            #if os(macOS)
            config.captureMicrophone = mixed
            config.excludesCurrentProcessAudio = true
            #endif
            config.channelCount = 1
            config.sampleRate = 48000
            let source = SCStream(filter: filter, configuration: config, delegate: self)
            try source.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.queue)
            if mixed { try source.addStreamOutput(output, type: .microphone, sampleHandlerQueue: output.queue) }
            stream = source
            starting = true
            try await source.startCapture()
            starting = false
            if stopping { await close(pendingReason); return }
            voice.screenStarted()
        } catch {
            starting = false
            if stopping { await close(pendingReason) }
            else { stop("无法开始录制，请检查系统授权和当前录制状态。") }
        }
    }

    func stop(_ reason: String? = nil) {
        guard !stopping else { return }
        stopping = true
        pendingReason = reason
        picker.remove(self)
        voice?.screenFinishing()
        if !starting { Task { await close(reason) } }
    }

    private func close(_ reason: String?) async {
        #if os(iOS)
        let task = UIApplication.shared.beginBackgroundTask(withName: "保存音轨")
        defer { if task != .invalid { UIApplication.shared.endBackgroundTask(task) } }
        #endif
        if let stream { try? await stream.stopCapture() }
        picker.isActive = false
        let warning = await samples?.finalize()
        stream = nil
        samples = nil
        voice?.screenFinished([reason, warning].compactMap { $0 }.joined(separator: " "))
    }
}
#endif
