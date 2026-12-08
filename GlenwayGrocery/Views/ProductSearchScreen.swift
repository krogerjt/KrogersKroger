import SwiftUI

struct ProductSearchScreen: View {
    let initialQuery: String
    let onPick: (ProductSummary) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [ProductSummary] = []
    @State private var loading = false
    @State private var error: String?
    @State private var sort: Sort = .relevance

    enum Sort: String, CaseIterable { case relevance = "Best match", price = "Lowest price", aisle = "By aisle" }

    var sorted: [ProductSummary] {
        switch sort {
        case .relevance: return results
        case .price: return results.sorted { ($0.unitPrice ?? .infinity) < ($1.unitPrice ?? .infinity) }
        case .aisle: return results.sorted { ($0.aisle?.number ?? .max) < ($1.aisle?.number ?? .max) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Picker("Sort", selection: $sort) {
                    ForEach(Sort.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)

                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                ForEach(sorted) { p in
                    Button { onPick(p); dismiss() } label: { ProductRow(product: p) }
                        .buttonStyle(.plain)
                }
            }
            .overlay { if loading { ProgressView() } }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Glenway Kroger")
            .onSubmit(of: .search) { Task { await search() } }
            .navigationTitle("Find a product")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task {
                if !initialQuery.isEmpty { query = initialQuery; await search() }
            }
        }
    }

    private func search() async {
        guard !query.isEmpty else { return }
        guard let loc = AppSettings.currentLocationId else { error = KrogerError.missingStore.localizedDescription; return }
        loading = true; error = nil
        defer { loading = false }
        do { results = try await KrogerClient.shared.searchProducts(query, locationId: loc, limit: 30) }
        catch { self.error = error.localizedDescription }
    }
}

struct ProductRow: View {
    let product: ProductSummary
    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: product.imageURL) { $0.resizable().scaledToFit() } placeholder: { Color.secondary.opacity(0.1) }
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(product.name).font(.subheadline).lineLimit(2)
                HStack(spacing: 6) {
                    if let size = product.size { Text(size) }
                    if let aisle = product.aisle { Label(aisle.label, systemImage: "signpost.right") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing) {
                if let price = product.unitPrice {
                    Text(price, format: .currency(code: "USD")).bold().foregroundStyle(product.isOnSale ? .green : .primary)
                }
                if product.isOnSale, let r = product.regularPrice {
                    Text(r, format: .currency(code: "USD")).font(.caption2).strikethrough().foregroundStyle(.secondary)
                }
            }
        }
    }
}
