import Foundation
import AVFoundation
import Speech


struct AppleSpeech: TranscriptProvider {
    let identifier = "Apple Speech · 系统 " + ProcessInfo.processInfo.operatingSystemVersionString
    static func requestAccess() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
            }
        }
        return SFSpeechRecognizer.authorizationStatus() == .authorized
    }
    func transcribe(_ url: URL, index: Int, language: String) async throws -> TranscriptPart {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw AnalysisFailure.denied }
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        guard rate > 0, rate < 500_000, file.length > 0 else { throw AnalysisFailure.recognition }
        let duration = Double(file.length) / rate
        var sections: [String] = []
        var readFrames = false
        while file.framePosition < file.length {
            try Task.checkCancellation()
            let frames = AVAudioFrameCount(min(file.length - file.framePosition, AVAudioFramePosition(rate * 45)))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
                throw AnalysisFailure.recognition
            }
            try file.read(into: buffer, frameCount: frames)
            // AAC padding can make the estimated frame count longer than the decoded stream.
            guard buffer.frameLength > 0 else { break }
            readFrames = true
            guard AudioDraft.hasSignal(buffer) else { continue }
            do {
                let result = try await recognize(buffer, source: duration <= 45 ? url : nil, language: language)
                sections.append(result)
            } catch AnalysisFailure.noText { continue }
        }
        guard readFrames else { throw AnalysisFailure.recognition }
        return TranscriptPart(id: index, text: sections.joined(separator: "\n"), duration: duration)
    }
    private func recognize(_ buffer: AVAudioPCMBuffer, source: URL?, language: String) async throws -> String {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw AnalysisFailure.denied }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else { throw AnalysisFailure.unavailable }
        let request: SFSpeechRecognitionRequest
        if let source { request = SFSpeechURLRecognitionRequest(url: source) }
        else { request = SFSpeechAudioBufferRecognitionRequest() }
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        let (stream, completion) = AsyncThrowingStream<String, Error>.makeStream()
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let result, result.isFinal {
                completion.yield(result.bestTranscription.formattedString)
                completion.finish()
            } else if let error = error as NSError? {
                if error.domain == "kAFAssistantErrorDomain" && error.code == 1110 {
                    completion.finish(throwing: AnalysisFailure.noText)
                } else {
                    completion.finish(throwing: SpeechIssue(code: error.code, language: language))
                }
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(90)) } catch { return }
            completion.finish(throwing: AnalysisFailure.timedOut)
        }
        defer {
            timeout.cancel()
            task.cancel()
            completion.finish()
            withExtendedLifetime(recognizer) {}
        }
        if let streamRequest = request as? SFSpeechAudioBufferRecognitionRequest {
            streamRequest.append(buffer)
            streamRequest.endAudio()
        }
        for try await result in stream {
            try Task.checkCancellation()
            guard !result.isEmpty else { throw AnalysisFailure.noText }
            return result
        }
        try Task.checkCancellation()
        throw AnalysisFailure.recognition
    }
}


private struct SpeechIssue: LocalizedError {
    let code: Int
    let language: String
    var errorDescription: String? {
        "Apple 本机转录失败（\(language)，错误 \(code)）。请检查转录语言和本机语音资源，再点重试。原录音已保留。"
    }
}
