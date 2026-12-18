import Foundation

struct Pipeline: Sendable {
    let speech: any TranscriptProvider
    let provider: any InsightProvider
    var photoProvider: (any LocalPhotoProvider)?
    func execute(event: LifeEvent, job: ProcessingJob, journal: Journal,
                 progress: @Sendable () async -> Void = {}) async throws {
        if event.isPhoto {
            guard let photoProvider else { throw AnalysisFailure.unavailable }
            let bytes = try await journal.original(event)
            try Task.checkCancellation()
            let result = try await photoProvider.inspect(bytes, event: event)
            try Task.checkCancellation()
            try await journal.publish(job, insights: result.insights, provider: result.provider,
                                      speech: nil, photo: result.details)
            return
        }
        var input = [event.text]
        var recognizer: String?
        if event.source == .audio {
            recognizer = speech.identifier + " · " + job.language
            input.append(contentsOf: job.segments.map(\.text))
            for i in job.segments.count..<event.transcriptionCount {
                try Task.checkCancellation()
                let url = try await journal.audioInput(event, job: job, part: i)
                let part = try await speech.transcribe(url, index: i, language: job.language)
                try Task.checkCancellation()
                // Leave the last segment retryable if none of the audio produced speech.
                if i == event.transcriptionCount - 1 && (Array(input.dropFirst()) + [part.text]).allSatisfy({
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }) { throw AnalysisFailure.noText }
                try await journal.checkpoint(job, part: part)
                input.append(part.text)
                await progress()
            }
        }
        try Task.checkCancellation()
        let output = try await provider.analyze(input.joined(separator: "\n"))
        try Task.checkCancellation()
        try await journal.publish(job, insights: output, provider: provider.identifier, speech: recognizer)
    }
}
