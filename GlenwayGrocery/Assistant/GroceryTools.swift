import Foundation

struct ToolSpec {
    let name: String
    let description: String
    let parameters: JSONValue   // JSON Schema (strict-compatible: all keys required, no extras)
}

/// The actions the assistant can take. Shared by every AI provider.
@MainActor
final class GroceryTools {
    let store: GroceryStore
    private var seen: [String: ProductSummary] = [:]

    init(store: GroceryStore) { self.store = store }

    static let systemPrompt = """
    You are the grocery assistant inside a personal shopping list app for the Kroger store on Glenway Ave in \
    Cincinnati. Use the tools to search real Glenway prices and aisles and to change the list. When adding items, \
    search first when the exact product matters (brand, size, price) and pass product_id; for simple staples you can \
    add by name and the app will match a product itself. Kroger search finds nothing when the term includes a size or \
    count, so search with brand and product only ("Diet Coke", not "Diet Coke 2 liter") and pick the size from the \
    results' size field. Prefer sale items and store brands when it saves money, and \
    say what you chose. Keep replies short: a sentence or two, then a compact list if useful, with prices in dollars.
    """

    static let specs: [ToolSpec] = [
        ToolSpec(name: "search_products",
                 description: "Search the Glenway Kroger for products. Returns name, size, regular and sale price, stock and aisle for up to 8 matches.",
                 parameters: ["type": "object", "additionalProperties": false, "required": ["query"],
                              "properties": ["query": ["type": "string", "description": "Brand and product only, no size or count, e.g. 'diet coke' or 'Kroger large eggs'"]]]),
        ToolSpec(name: "add_items",
                 description: "Add items to the shopping list. product_id comes from search_products; use null to let the app match the product.",
                 parameters: ["type": "object", "additionalProperties": false, "required": ["items"],
                              "properties": ["items": ["type": "array", "items": [
                                  "type": "object", "additionalProperties": false, "required": ["name", "quantity", "product_id"],
                                  "properties": [
                                      "name": ["type": "string"],
                                      "quantity": ["type": "integer"],
                                      "product_id": ["type": ["string", "null"]],
                                  ]]]]]),
        ToolSpec(name: "remove_items",
                 description: "Remove items from the list by name.",
                 parameters: ["type": "object", "additionalProperties": false, "required": ["names"],
                              "properties": ["names": ["type": "array", "items": ["type": "string"]]]]),
        ToolSpec(name: "get_list",
                 description: "Get the current list with quantities, prices, aisles, what's checked off, and the estimated total.",
                 parameters: ["type": "object", "additionalProperties": false, "required": [], "properties": [:]]),
        ToolSpec(name: "get_shopping_history",
                 description: "Get items that are probably running low and the user's usual weekly basket, learned from past trips.",
                 parameters: ["type": "object", "additionalProperties": false, "required": [], "properties": [:]]),
    ]

    /// Runs one tool call. Returns a JSON string for the model; errors come back as {"error": ...}.
    func run(name: String, arguments: JSONValue) async -> (output: String, isError: Bool) {
        do {
            let result: JSONValue
            switch name {
            case "search_products": result = try await search(arguments["query"]?.stringValue ?? "")
            case "add_items": result = try await addItems(arguments["items"]?.arrayValue ?? [])
            case "remove_items": result = removeItems(arguments["names"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            case "get_list": result = listSnapshot()
            case "get_shopping_history": result = historySnapshot()
            default: return (JSONValue.object(["error": .string("Unknown tool \(name)")]).jsonString, true)
            }
            return (result.jsonString, false)
        } catch {
            return (JSONValue.object(["error": .string(error.localizedDescription)]).jsonString, true)
        }
    }

    private func search(_ query: String) async throws -> JSONValue {
        guard let loc = AppSettings.currentLocationId else { throw KrogerError.missingStore }
        let results = try await KrogerClient.shared.searchProducts(query, locationId: loc, limit: 8)
        for r in results { seen[r.id] = r }
        return .array(results.map(Self.json))
    }

    private func addItems(_ items: [JSONValue]) async throws -> JSONValue {
        var added: [JSONValue] = []
        for entry in items {
            guard let name = entry["name"]?.stringValue else { continue }
            let qty = entry["quantity"]?.intValue ?? 1
            var product: ProductSummary?
            if let id = entry["product_id"]?.stringValue {
                product = seen[id]
                if product == nil, let loc = AppSettings.currentLocationId {
                    product = try? await KrogerClient.shared.product(id: id, locationId: loc)
                }
            }
            let item = store.add(name: product?.name ?? name, quantity: qty, product: product)
            added.append(["name": .string(item.name), "quantity": .number(Double(item.quantity))])
        }
        return ["added": .array(added)]
    }

    private func removeItems(_ names: [String]) -> JSONValue {
        var removed: [JSONValue] = [], missing: [JSONValue] = []
        for n in names {
            if let item = store.find(named: n) { removed.append(.string(item.name)); store.remove(item) }
            else { missing.append(.string(n)) }
        }
        return ["removed": .array(removed), "not_found": .array(missing)]
    }

    private func listSnapshot() -> JSONValue {
        let items = store.items()
        let total = items.compactMap(\.lineTotal).reduce(0, +)
        return [
            "items": .array(items.map { i in
                .object([
                    "name": .string(i.name), "quantity": .number(Double(i.quantity)),
                    "checked_off": .bool(i.isChecked),
                    "unit_price": i.unitPrice.map(JSONValue.number) ?? .null,
                    "on_sale": .bool(i.isOnSale),
                    "aisle": i.aisleLabel.map(JSONValue.string) ?? .null,
                ])
            }),
            "estimated_total": .number((total * 100).rounded() / 100),
            "weekly_budget": .number(AppSettings.shared.weeklyBudget),
        ]
    }

    private func historySnapshot() -> JSONValue {
        let history = store.history()
        let onList = Set(store.items().map { GroceryItem.normalize($0.name) })
        return [
            "running_low": .array(Predictions.suggestions(history: history, onList: onList).map {
                .object(["name": .string($0.name), "buys_every_days": .number(Double($0.everyDays)),
                         "days_since_last": .number(Double($0.daysSinceLast))])
            }),
            "usual_basket": .array(Predictions.usualBasket(history: history).map(JSONValue.string)),
            "trips_recorded": .number(Double(Set(history.map { Calendar.current.startOfDay(for: $0.date) }).count)),
        ]
    }

    static func json(_ p: ProductSummary) -> JSONValue {
        .object([
            "product_id": .string(p.id), "name": .string(p.name),
            "size": p.size.map(JSONValue.string) ?? .null,
            "regular_price": p.regularPrice.map(JSONValue.number) ?? .null,
            "sale_price": (p.isOnSale ? p.promoPrice : nil).map(JSONValue.number) ?? .null,
            "stock": p.stockLevel.map(JSONValue.string) ?? .null,
            "aisle": p.aisle.map { JSONValue.string($0.label) } ?? .null,
        ])
    }
}

/// One conversation with one AI provider.
@MainActor
protocol AssistantProvider: AnyObject {
    func send(_ text: String, tools: GroceryTools) async throws -> String
    func reset()
}

enum AssistantError: LocalizedError {
    case missingKey(String)
    case http(Int, String)
    case refused
    case tooManySteps

    var errorDescription: String? {
        switch self {
        case .missingKey(let p): return "Add your \(p) API key in Settings."
        case .http(let code, let body): return "AI request failed (\(code)): \(body.prefix(300))"
        case .refused: return "The model declined that request."
        case .tooManySteps: return "The assistant took too many steps; try a smaller request."
        }
    }
}

enum HTTP {
    static func postJSON(_ url: URL, headers: [String: String], body: JSONValue) async throws -> JSONValue {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw AssistantError.http(code, String(decoding: data, as: UTF8.self)) }
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }
}
