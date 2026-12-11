import SwiftUI
import SwiftData

struct ListScreen: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \GroceryItem.createdAt) private var items: [GroceryItem]
    @Query(sort: \PurchaseRecord.date) private var history: [PurchaseRecord]
    @State private var settings = AppSettings.shared
    @State private var newItemText = ""
    @State private var matchingItem: GroceryItem?
    @State private var aisleItem: GroceryItem?
    @State private var aisleText = ""
    @State private var showSearch = false
    @State private var refreshing = false
    @State private var showScanner = false

    private var store: GroceryStore { GroceryStore(context: context) }

    private var total: Double { items.filter { !$0.isChecked }.compactMap(\.lineTotal).reduce(0, +) + cartTotal }
    private var cartTotal: Double { items.filter(\.isChecked).compactMap(\.lineTotal).reduce(0, +) }
    private var savings: Double { items.map(\.lineSavings).reduce(0, +) }

    private var suggestions: [RestockSuggestion] {
        Predictions.suggestions(history: history, onList: Set(items.map { GroceryItem.normalize($0.name) }))
    }

    var body: some View {
        NavigationStack {
            List {
                if !settings.hasKroger {
                    Section {
                        Label("Add your Kroger keys and pick the Glenway store in Settings to see prices and aisles.",
                              systemImage: "info.circle")
                            .font(.footnote)
                    }
                }
                if !items.isEmpty {
                    Section { BudgetHeader(total: total, inCart: cartTotal, savings: savings, budget: settings.weeklyBudget) }
                }
                if !suggestions.isEmpty {
                    Section("Running low?") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(suggestions.prefix(8)) { s in
                                    Button {
                                        store.add(name: s.name)
                                    } label: {
                                        Label(s.name, systemImage: "plus").font(.subheadline)
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        }
                    }
                }
                ForEach(AisleSorter.sections(for: items)) { section in
                    Section(section.title) {
                        ForEach(section.items) { item in
                            ItemRow(item: item,
                                    onToggle: { store.toggle(item) },
                                    onChoose: { product in store.choose(product, for: item) },
                                    onDismissSuggestions: { item.suggestions = []; item.suggestionReason = nil; store.save() })
                                .contentShape(Rectangle())
                                .onTapGesture { matchingItem = item }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) { store.remove(item) } label: { Label("Delete", systemImage: "trash") }
                                }
                                .swipeActions(edge: .leading) {
                                    Button { item.isWatched.toggle(); store.save() } label: {
                                        Label(item.isWatched ? "Unwatch" : "Watch price", systemImage: item.isWatched ? "bell.slash" : "bell")
                                    }.tint(.orange)
                                    Button { aisleText = item.aisleNumber.map(String.init) ?? ""; aisleItem = item } label: {
                                        Label("Set aisle", systemImage: "signpost.right")
                                    }.tint(.blue)
                                }
                        }
                    }
                }
            }
            .overlay {
                if items.isEmpty {
                    ContentUnavailableView("Your list is empty", systemImage: "cart",
                                           description: Text("Type below, or ask the assistant to plan your week."))
                }
            }
            .navigationTitle(settings.storeName.isEmpty ? "Groceries" : "Glenway Kroger")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { Task { refreshing = true; await store.refreshPrices(); refreshing = false } } label: {
                        if refreshing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(!settings.hasKroger || refreshing)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showScanner = true } label: { Image(systemName: "barcode.viewfinder") }
                    Button { showSearch = true } label: { Image(systemName: "magnifyingglass") }
                    if items.contains(where: \.isChecked) {
                        Button("Done") { store.finishTrip() }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                QuickAddBar(text: $newItemText) { text in
                    store.addTyped(QuickAddParser.split(text))
                }
            }
            .sheet(item: $matchingItem) { item in
                ProductSearchScreen(initialQuery: item.suggestedQuery ?? item.name) { product in
                    store.choose(product, for: item)
                }
            }
            .sheet(isPresented: $showSearch) {
                ProductSearchScreen(initialQuery: "") { product in
                    store.add(name: product.name, product: product)
                }
            }
            .sheet(isPresented: $showScanner) {
                BarcodeScanScreen { code in
                    showScanner = false
                    Task { await store.addScanned(code: code) }
                }
            }
            .alert("Set aisle", isPresented: Binding(get: { aisleItem != nil }, set: { if !$0 { aisleItem = nil } })) {
                TextField("12, Produce, Deli...", text: $aisleText)
                Button("Save") { if let item = aisleItem { store.setAisle(item, label: aisleText) }; aisleItem = nil }
                Button("Cancel", role: .cancel) { aisleItem = nil }
            } message: {
                Text("The app remembers this for next time.")
            }
            .refreshable { await store.refreshPrices() }
        }
    }
}

struct BudgetHeader: View {
    let total: Double
    let inCart: Double
    let savings: Double
    let budget: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(total, format: .currency(code: "USD")).font(.title2.bold())
                Text("estimated").foregroundStyle(.secondary)
                Spacer()
                if savings > 0 {
                    Text("Saving \(savings, format: .currency(code: "USD"))")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.green)
                }
            }
            if budget > 0 {
                ProgressView(value: min(total / budget, 1))
                    .tint(total > budget ? .red : .accentColor)
                Text("\(inCart, format: .currency(code: "USD")) in cart · budget \(budget, format: .currency(code: "USD"))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

struct ItemRow: View {
    let item: GroceryItem
    let onToggle: () -> Void
    var onChoose: (ProductSummary) -> Void = { _ in }
    var onDismissSuggestions: () -> Void = {}

    private var isMatching: Bool { SuggestionStatus.shared.pending.contains(item.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            mainRow
            if !item.isChecked {
                let picks = item.suggestions
                if !picks.isEmpty {
                    SuggestionStrip(products: picks,
                                    title: item.productId == nil ? "Pick a product" : "Other options",
                                    reason: item.productId == nil ? item.suggestionReason : nil,
                                    onChoose: onChoose, onDismiss: onDismissSuggestions)
                }
            }
        }
        .opacity(item.isChecked ? 0.5 : 1)
    }

    private var mainRow: some View {
        HStack(spacing: 12) {
            Button(action: onToggle) {
                Image(systemName: item.isChecked ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(item.isChecked ? .green : .secondary)
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.success, trigger: item.isChecked)

            AsyncImage(url: item.imageURL.flatMap(URL.init(string:))) { img in
                img.resizable().scaledToFit()
            } placeholder: {
                Color.secondary.opacity(0.1)
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay { if isMatching { ProgressView() } }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if item.quantity > 1 { Text("\(item.quantity)×").foregroundStyle(.secondary) }
                    Text(item.name).strikethrough(item.isChecked).lineLimit(2)
                    if item.isWatched { Image(systemName: "bell.fill").font(.caption2).foregroundStyle(.orange) }
                }
                HStack(spacing: 6) {
                    if let size = item.size { Text(size) }
                    if item.stockLevel == "LOW" { Text("Low stock").foregroundStyle(.orange) }
                    if item.stockLevel == "TEMPORARILY_OUT_OF_STOCK" { Text("Out of stock").foregroundStyle(.red) }
                    if isMatching { Label("Finding products…", systemImage: "sparkles") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if let price = item.lineTotal {
                    Text(price, format: .currency(code: "USD")).font(.subheadline.weight(.semibold))
                        .foregroundStyle(item.isOnSale ? .green : .primary)
                }
                if item.isOnSale, let r = item.regularPrice {
                    Text((r * Double(item.quantity)), format: .currency(code: "USD"))
                        .font(.caption2).strikethrough().foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Real products the AI picked for a typed line. Tap one to use it.
struct SuggestionStrip: View {
    let products: [ProductSummary]
    let title: String
    let reason: String?
    let onChoose: (ProductSummary) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                Text(title)
                if let reason, !reason.isEmpty { Text("· \(reason)").lineLimit(1) }
                Spacer()
                Button(action: onDismiss) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
            }
            .font(.caption).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(products) { p in
                        Button { onChoose(p) } label: { SuggestionCard(product: p) }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .padding(.leading, 40)
    }
}

struct SuggestionCard: View {
    let product: ProductSummary

    var body: some View {
        HStack(spacing: 8) {
            AsyncImage(url: product.imageURL) { $0.resizable().scaledToFit() } placeholder: { Color.secondary.opacity(0.1) }
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(product.name).font(.caption).lineLimit(2).foregroundStyle(.primary)
                HStack(spacing: 4) {
                    if let price = product.unitPrice {
                        Text(price, format: .currency(code: "USD")).bold()
                            .foregroundStyle(product.isOnSale ? .green : .primary)
                    }
                    if let size = product.size { Text(size).foregroundStyle(.secondary) }
                }
                .font(.caption2)
            }
            .frame(width: 130, alignment: .leading)
        }
        .padding(8)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct QuickAddBar: View {
    @Binding var text: String
    let onSubmit: (String) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            TextField("Add items: eggs, 2 milk, bananas", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .submitLabel(.done)
                .onSubmit(submit)
            Button(action: submit) { Image(systemName: "plus.circle.fill").font(.title2) }
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding()
        .background(.bar)
    }

    private func submit() {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        onSubmit(t)
        text = ""
        focused = true
    }
}

/// "eggs, 2 milk, bananas" -> [eggs ×1, milk ×2, bananas ×1]
enum QuickAddParser {
    struct Part: Equatable { let name: String; let quantity: Int }

    static func split(_ text: String) -> [Part] {
        text
            .split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { chunk in
                let words = chunk.split(separator: " ", maxSplits: 1)
                if words.count == 2, let n = Int(words[0].replacingOccurrences(of: "x", with: "")), n > 0, n < 100 {
                    return Part(name: String(words[1]), quantity: n)
                }
                return Part(name: chunk, quantity: 1)
            }
    }
}
