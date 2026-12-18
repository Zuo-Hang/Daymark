import SwiftUI
import Speech
#if os(iOS)
import BackgroundTasks
#endif

@MainActor @Observable final class ProcessingService {
    static let taskID = "com.example.daymark.processing"
    private let journal: Journal
    private var worker: Task<Void, Never>?
    private var running: UUID?
    private var suspended = false
    private(set) var records: [UUID: ProcessingRecord] = [:]
    var notice: String?
    var language = UserDefaults.standard.string(forKey: "processing.language") ?? "zh-CN" {
        didSet { UserDefaults.standard.set(language, forKey: "processing.language") }
    }
    private(set) var automatic = UserDefaults.standard.bool(forKey: "processing.auto")
    private(set) var autoSpeech = UserDefaults.standard.bool(forKey: "processing.speech")
    private(set) var photoMode = PhotoMode(rawValue: UserDefaults.standard.string(forKey: "processing.photoMode") ?? "") ?? .automatic
    func setPhotoMode(_ mode: PhotoMode) async {
        photoMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "processing.photoMode")
        let images = Set(await journal.events.filter(\.isPhoto).map(\.id))
        let jobs = await journal.processing.values.compactMap(\.job).filter {
            images.contains($0.eventID) && $0.automatic && ($0.state == .running || $0.state == .queued)
        }
        for job in jobs where mode == .manual || job.id == running {
            await cancel(job)
        }
    }
    private func automaticEnabled(_ event: LifeEvent) -> Bool {
        if event.isPhoto { return photoMode != .manual }
        return event.source == .audio ? autoSpeech : automatic
    }
    init(journal: Journal) { self.journal = journal }
    var pending: Bool {
        records.values.contains { $0.job?.state == .queued || $0.job?.state == .running }
    }
    func reload() async { records = await journal.processing }
    func setAutomatic(_ enabled: Bool, audio: Bool) async {
        if audio {
            if enabled, !(await AppleSpeech.requestAccess()) { notice = AnalysisFailure.denied.localizedDescription; return }
            autoSpeech = enabled
            UserDefaults.standard.set(enabled, forKey: "processing.speech")
        } else {
            automatic = enabled
            UserDefaults.standard.set(enabled, forKey: "processing.auto")
        }
        if !enabled {
            let items = await journal.events
            let jobs = records.values.compactMap(\.job).filter { job in
                job.automatic && items.contains { $0.id == job.eventID && !$0.isPhoto && ($0.source == .audio) == audio }
            }
            for job in jobs { await cancel(job) }
        }
    }
    func submit(_ event: LifeEvent, automaticRequest: Bool = false, regenerate: Bool = false) async {
        guard event.canAnalyze else { return }
        if automaticRequest && !automaticEnabled(event) { return }
        if event.source == .audio && !automaticRequest {
            guard await AppleSpeech.requestAccess() else { notice = AnalysisFailure.denied.localizedDescription; return }
        }
        do {
            try await journal.enqueue(event, language: language,
                                      automatic: automaticRequest, regenerate: regenerate)
            await reload()
            schedule()
            start()
        } catch { notice = error.localizedDescription }
    }
    func cancel(_ job: ProcessingJob) async {
        do {
            try await journal.endJob(job, state: .cancelled)
            if running == job.id { worker?.cancel() }
            await reload()
        } catch { notice = error.localizedDescription }
    }
    func forget(_ event: LifeEvent) async throws {
        let id = records[event.id]?.job?.id
        try await journal.clearProcessing(event)
        if let id, id == running { worker?.cancel() }
        await reload()
    }
    func start() {
        guard worker == nil, !suspended, pending else { return }
        worker = Task {
            var retryNext = true
            defer {
                worker = nil
                running = nil
                if retryNext && records.values.contains(where: { $0.job?.state == .queued }) { start() }
            }
            do {
                while !Task.isCancelled, !suspended, let (event,job) = try await journal.claim() {
                    running = job.id
                    await reload()
                    do {
                        if job.automatic && !automaticEnabled(event) {
                            try await journal.endJob(job, state: .cancelled)
                        } else {
                            let provider = ExtractiveProvider()
                            let pipe = Pipeline(speech: AppleSpeech(), provider: provider, photoProvider: PhotoAnalyzer(mode: photoMode))
                            try await pipe.execute(event: event, job: job, journal: journal) { [weak self] in
                                await self?.reload()
                            }
                        }
                    } catch {
                        if Task.isCancelled {
                            try await journal.endJob(job, state: .queued)
                        } else {
                            let issue = (error as? LocalizedError)?.errorDescription ?? "本机处理失败，请检查输入或设备能力后重试。"
                            try await journal.endJob(job, state: .failed, issue: issue)
                        }
                    }
                    running = nil
                    await reload()
                }
                await reload()
            } catch { retryNext = false; notice = error.localizedDescription }
        }
    }
    func foreground() { suspended = false; start() }
    func pause() {
        suspended = true
        worker?.cancel()
        schedule()
    }
    func backgroundRun() async {
        suspended = false
        start()
        await withTaskCancellationHandler {
            await worker?.value
        } onCancel: {
            Task { @MainActor in self.pause() }
        }
        if pending { schedule() }
    }
    private func schedule() {
        guard pending else { return }
        #if os(iOS)
        let request = BGAppRefreshTaskRequest(identifier: Self.taskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60)
        do { try BGTaskScheduler.shared.submit(request) }
        catch { /* Foreground continuation remains available. */ }
        #endif
    }
}
