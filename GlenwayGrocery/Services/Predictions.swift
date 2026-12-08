import Foundation

struct RestockSuggestion: Identifiable, Hashable {
    let name: String
    let productId: String?
    let everyDays: Int
    let daysSinceLast: Int
    var id: String { name }
}

/// Learns how often you buy things and suggests them a little before you run out.
enum Predictions {
    static func suggestions(history: [PurchaseRecord], onList: Set<String>, now: Date = Date()) -> [RestockSuggestion] {
        let groups = Dictionary(grouping: history) { GroceryItem.normalize($0.name) }
        var out: [RestockSuggestion] = []
        for (key, records) in groups where !onList.contains(key) {
            let dates = Set(records.map { Calendar.current.startOfDay(for: $0.date) }).sorted()
            guard dates.count >= 3, let last = dates.last else { continue }
            let gaps = zip(dates.dropFirst(), dates).map { $0.timeIntervalSince($1) / 86_400 }
            let avg = gaps.reduce(0, +) / Double(gaps.count)
            let since = now.timeIntervalSince(last) / 86_400
            if avg >= 1, since >= avg * 0.85 {
                let name = records.last?.name ?? key
                out.append(RestockSuggestion(name: name, productId: records.last?.productId,
                                             everyDays: Int(avg.rounded()), daysSinceLast: Int(since)))
            }
        }
        return out.sorted { Double($0.daysSinceLast) / Double($0.everyDays) > Double($1.daysSinceLast) / Double($1.everyDays) }
    }

    /// Items bought on at least half of your trips: your "usual basket".
    static func usualBasket(history: [PurchaseRecord]) -> [String] {
        let trips = Set(history.map { Calendar.current.startOfDay(for: $0.date) })
        guard trips.count >= 3 else { return [] }
        let counts = Dictionary(grouping: history) { GroceryItem.normalize($0.name) }
            .mapValues { Set($0.map { Calendar.current.startOfDay(for: $0.date) }).count }
        return counts.filter { Double($0.value) >= Double(trips.count) * 0.5 }.keys.sorted()
    }
}
