import Foundation

struct Checklist: Codable, Equatable {
    struct Item: Identifiable, Codable, Equatable {
        var id = UUID()
        var title: String
        var done = false
    }

    private(set) var items: [Item] = []
    var completed: Int { items.filter(\.done).count }

    mutating func add(_ text: String) {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        items.insert(Item(title: title), at: 0)
    }

    mutating func toggle(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].done.toggle()
    }

    mutating func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }
}
