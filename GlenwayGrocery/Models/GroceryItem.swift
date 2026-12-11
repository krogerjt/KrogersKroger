import Foundation
import SwiftData

@Model
final class GroceryItem {
    var id: UUID = UUID()
    var name: String = ""
    var quantity: Int = 1
    var note: String = ""
    var isChecked: Bool = false
    var createdAt: Date = Date()
    var checkedAt: Date?

    // Matched Kroger product (filled by search or auto-match)
    var productId: String?
    var brand: String?
    var size: String?
    var imageURL: String?
    var regularPrice: Double?
    var promoPrice: Double?
    var stockLevel: String?
    var priceUpdatedAt: Date?

    // Where it lives in the Glenway store
    var aisleLabel: String?
    var aisleNumber: Int?

    /// Notify when this item goes on sale.
    var isWatched: Bool = false

    // AI product suggestions for what you typed (see ProductSuggester)
    var suggestionsData: Data?
    var suggestionReason: String?
    var suggestedQuery: String?

    init(name: String, quantity: Int = 1, note: String = "") {
        self.name = name
        self.quantity = quantity
        self.note = note
    }

    /// Price you'd pay today (sale price wins).
    var unitPrice: Double? {
        if let promo = promoPrice, promo > 0 { return promo }
        return regularPrice
    }

    var lineTotal: Double? { unitPrice.map { $0 * Double(quantity) } }

    var lineSavings: Double {
        guard let r = regularPrice, let p = promoPrice, p > 0, p < r else { return 0 }
        return (r - p) * Double(quantity)
    }

    var isOnSale: Bool { lineSavings > 0 }

    /// Key used to remember aisle corrections and purchase history.
    var memoryKey: String { productId ?? GroceryItem.normalize(name) }

    /// Real products suggested for this line, best first. When the best one was applied
    /// automatically, these are the alternatives.
    var suggestions: [ProductSummary] {
        get { suggestionsData.flatMap { try? JSONDecoder().decode([ProductSummary].self, from: $0) } ?? [] }
        set { suggestionsData = newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue) }
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func apply(_ product: ProductSummary) {
        productId = product.id
        brand = product.brand
        size = product.size
        imageURL = product.imageURL?.absoluteString
        regularPrice = product.regularPrice
        promoPrice = product.promoPrice
        stockLevel = product.stockLevel
        priceUpdatedAt = Date()
        if let aisle = product.aisle {
            aisleLabel = aisle.label
            aisleNumber = aisle.number
        }
    }
}

/// An aisle you set by hand in the store. Wins over Kroger's data next time.
@Model
final class AisleMemory {
    @Attribute(.unique) var key: String = ""
    var aisleLabel: String = ""
    var aisleNumber: Int?
    var updatedAt: Date = Date()

    init(key: String, aisleLabel: String, aisleNumber: Int?) {
        self.key = key
        self.aisleLabel = aisleLabel
        self.aisleNumber = aisleNumber
    }
}

/// One line of a finished trip, used for run-out predictions and spending history.
@Model
final class PurchaseRecord {
    var name: String = ""
    var productId: String?
    var price: Double?
    var quantity: Int = 1
    var date: Date = Date()

    init(name: String, productId: String?, price: Double?, quantity: Int, date: Date = Date()) {
        self.name = name
        self.productId = productId
        self.price = price
        self.quantity = quantity
        self.date = date
    }
}
