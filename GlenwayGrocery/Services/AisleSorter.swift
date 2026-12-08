import Foundation

struct AisleSection: Identifiable {
    let id: String
    let title: String
    let sortKey: Int
    var items: [GroceryItem]
}

/// Groups the list into a walking route: numbered aisles in order, named departments
/// (produce, deli, meat...) where they usually sit, unknowns, then what's already in the cart.
enum AisleSorter {
    static let unknownKey = Int.max - 1
    static let cartKey = Int.max

    /// Rough Kroger layout: produce near the entrance, dairy/frozen at the far end.
    static let departmentOrder: [String: Int] = [
        "produce": -30, "floral": -31, "bakery": -20, "deli": -19, "meat": 900, "seafood": 901,
        "dairy": 950, "frozen": 960, "pharmacy": 980,
    ]

    static func sortKey(label: String?, number: Int?) -> Int {
        if let number { return number }
        guard let label = label?.lowercased() else { return unknownKey }
        for (dept, key) in departmentOrder where label.contains(dept) { return key }
        return unknownKey - 1   // named but unplaced: just before unknowns
    }

    static func sections(for items: [GroceryItem]) -> [AisleSection] {
        var byKey: [String: AisleSection] = [:]
        for item in items {
            let key: Int
            let title: String
            if item.isChecked {
                key = cartKey; title = "In the cart"
            } else if item.aisleLabel == nil && item.aisleNumber == nil {
                key = unknownKey; title = "Unknown aisle"
            } else {
                key = sortKey(label: item.aisleLabel, number: item.aisleNumber)
                title = item.aisleLabel ?? "Aisle \(item.aisleNumber ?? 0)"
            }
            let id = "\(key)|\(title)"
            byKey[id, default: AisleSection(id: id, title: title, sortKey: key, items: [])].items.append(item)
        }
        return byKey.values
            .map { s in var s = s; s.items.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }; return s }
            .sorted { ($0.sortKey, $0.title) < ($1.sortKey, $1.title) }
    }
}
