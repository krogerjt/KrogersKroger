import Foundation
import SwiftData
import UserNotifications

/// All list operations in one place, shared by the screens and the AI assistant.
@MainActor
final class GroceryStore {
    let context: ModelContext
    init(context: ModelContext) { self.context = context }

    // MARK: Reading

    func items() -> [GroceryItem] {
        (try? context.fetch(FetchDescriptor<GroceryItem>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }

    func history() -> [PurchaseRecord] {
        (try? context.fetch(FetchDescriptor<PurchaseRecord>(sortBy: [SortDescriptor(\.date)]))) ?? []
    }

    func find(named name: String) -> GroceryItem? {
        let key = GroceryItem.normalize(name)
        return items().first { GroceryItem.normalize($0.name) == key }
            ?? items().first { GroceryItem.normalize($0.name).contains(key) }
    }

    // MARK: Writing

    /// Adds an item (or bumps the quantity if it's already on the list), then
    /// matches it to a Glenway product in the background for price and aisle.
    @discardableResult
    func add(name: String, quantity: Int = 1, product: ProductSummary? = nil, autoMatch: Bool = true) -> GroceryItem {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = items().first(where: { !$0.isChecked && GroceryItem.normalize($0.name) == GroceryItem.normalize(clean) }) {
            existing.quantity += max(quantity, 1)
            if let product { apply(product, to: existing) }
            save()
            return existing
        }
        let item = GroceryItem(name: clean, quantity: max(quantity, 1))
        context.insert(item)
        if let product {
            apply(product, to: item)
        } else {
            applyAisleMemory(to: item)
            if autoMatch { Task { await ProductSuggester.suggest(for: [item], store: self) } }
        }
        save()
        return item
    }

    func apply(_ product: ProductSummary, to item: GroceryItem) {
        item.apply(product)
        applyAisleMemory(to: item)
        save()
    }

    /// You picked a product for this line (from the suggestions or from search).
    func choose(_ product: ProductSummary, for item: GroceryItem) {
        item.suggestions = []
        item.suggestionReason = nil
        apply(product, to: item)
    }

    /// Adds several typed lines and suggests products for all of them in one batch.
    func addTyped(_ parts: [QuickAddParser.Part]) {
        let added = parts.map { add(name: $0.name, quantity: $0.quantity, autoMatch: false) }
        let fresh = added.filter { $0.productId == nil }
        guard !fresh.isEmpty else { return }
        Task { await ProductSuggester.suggest(for: fresh, store: self) }
    }

    func remove(_ item: GroceryItem) {
        context.delete(item)
        save()
    }

    func toggle(_ item: GroceryItem) {
        item.isChecked.toggle()
        item.checkedAt = item.isChecked ? Date() : nil
        save()
    }

    /// You set the aisle by hand; remember it for this product from now on.
    func setAisle(_ item: GroceryItem, label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespaces)
        let number = Int(trimmed.filter(\.isNumber))
        let display = trimmed.allSatisfy(\.isNumber) ? "Aisle \(trimmed)" : trimmed.capitalized
        item.aisleLabel = display
        item.aisleNumber = number
        let key = item.memoryKey
        let existing = try? context.fetch(FetchDescriptor<AisleMemory>(predicate: #Predicate { $0.key == key })).first
        if let existing {
            existing.aisleLabel = display; existing.aisleNumber = number; existing.updatedAt = Date()
        } else {
            context.insert(AisleMemory(key: key, aisleLabel: display, aisleNumber: number))
        }
        save()
    }

    /// Records checked items as purchases (for predictions) and clears them.
    func finishTrip() {
        let now = Date()
        for item in items() where item.isChecked {
            context.insert(PurchaseRecord(name: item.name, productId: item.productId,
                                          price: item.unitPrice, quantity: item.quantity, date: now))
            context.delete(item)
        }
        save()
    }

    // MARK: Kroger

    func autoMatch(_ item: GroceryItem) async {
        await ProductSuggester.suggest(for: [item], store: self)
    }

    /// Refreshes prices for everything on the list; returns items that just went on sale.
    @discardableResult
    func refreshPrices() async -> [GroceryItem] {
        guard let loc = AppSettings.currentLocationId else { return [] }
        var newlyOnSale: [GroceryItem] = []
        var unmatched: [GroceryItem] = []
        for item in items() {
            if let id = item.productId {
                let wasOnSale = item.isOnSale
                if let p = try? await KrogerClient.shared.product(id: id, locationId: loc) {
                    apply(p, to: item)
                    if item.isWatched && item.isOnSale && !wasOnSale { newlyOnSale.append(item) }
                }
            } else if item.suggestions.isEmpty && !item.isChecked {
                unmatched.append(item)
            }
        }
        await ProductSuggester.suggest(for: unmatched, store: self)
        for item in newlyOnSale { Notifier.saleAlert(for: item) }
        return newlyOnSale
    }

    // MARK: Helpers

    private func applyAisleMemory(to item: GroceryItem) {
        let key = item.memoryKey
        if let mem = try? context.fetch(FetchDescriptor<AisleMemory>(predicate: #Predicate { $0.key == key })).first {
            item.aisleLabel = mem.aisleLabel
            item.aisleNumber = mem.aisleNumber
        }
    }

    func save() { try? context.save() }
}

enum Notifier {
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func saleAlert(for item: GroceryItem) {
        let content = UNMutableNotificationContent()
        content.title = "\(item.name) is on sale at Glenway"
        if let p = item.promoPrice, let r = item.regularPrice {
            content.body = String(format: "Now $%.2f (was $%.2f)", p, r)
        }
        let req = UNNotificationRequest(identifier: "sale-\(item.id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}
