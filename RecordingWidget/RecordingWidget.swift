import ActivityKit
import SwiftUI
import WidgetKit
import AppIntents

@main
struct RecordingWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingAttributes.self) { context in
            HStack {
                Label("录音中", systemImage: "mic.fill").foregroundStyle(.red)
                Text(context.state.start, style: .timer).monospacedDigit()
                Button(intent: StopRecordingIntent(session: context.attributes.sessionID)) {
                    Label("停止", systemImage: "stop.fill")
                }.tint(.red).buttonStyle(.borderedProminent)
            }.padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Label("录音中", systemImage: "mic.fill") }
                DynamicIslandExpandedRegion(.trailing) {
                    Button(intent: StopRecordingIntent(session: context.attributes.sessionID)) { Text("停止") }.tint(.red)
                }
                DynamicIslandExpandedRegion(.bottom) { Text(context.state.start, style: .timer) }
            } compactLeading: {
                Image(systemName: "mic.fill").foregroundStyle(.red)
            } compactTrailing: {
                Text("录音")
            } minimal: { Image(systemName: "mic.fill").foregroundStyle(.red) }
        }
    }
}
