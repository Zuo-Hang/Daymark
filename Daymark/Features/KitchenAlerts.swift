import Foundation
import UserNotifications
import Vision

enum KitchenAlerts {
    static func cancel(_ ids: Set<UUID>) {
        let center = UNUserNotificationCenter.current()
        let names = ids.map { "kitchen." + $0.uuidString }
        center.removePendingNotificationRequests(withIdentifiers: names)
        center.removeDeliveredNotifications(withIdentifiers: names)
    }
    static func schedule(id: UUID, date: Date, timer: Bool) async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        guard try await center.requestAuthorization(options: [.alert,.sound]) else { return false }
        guard date > Date() else { return false }
        let content = UNMutableNotificationContent()
        content.title = "Daymark"
        content.body = timer ? "烹饪计时结束，请查看当前步骤。" : "有食材即将到期，请查看库存。"
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1,date.timeIntervalSinceNow), repeats: false)
        let request = UNNotificationRequest(identifier: "kitchen." + id.uuidString, content: content, trigger: trigger)
        try await center.add(request)
        return true
    }
}

enum OrderReader {
    static func recognize(_ data: Data) async throws -> [OrderLine] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans","en-US"]
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(data: data, options: [:])
            try handler.perform([request])
            return OrderLine.candidates(request.results?.compactMap { $0.topCandidates(1).first?.string } ?? [])
        }.value
    }
}
