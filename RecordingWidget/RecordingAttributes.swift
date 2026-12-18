#if os(iOS)
import ActivityKit
import AppIntents
import Foundation

struct RecordingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable { let start: Date }
    let sessionID: String
}

struct StopRecordingIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "停止 Daymark 录音"
    static var isDiscoverable: Bool = false
    @Parameter(title: "录音标识") var sessionID: String
    init() {}
    init(session: String) { sessionID = session }
    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        if let active = VoiceCapture.active, active.draft?.id.uuidString == sessionID {
            active.finish()
        }
        #endif
        return .result()
    }
}
#endif
