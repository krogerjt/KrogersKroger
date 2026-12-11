import Foundation
import Observation

/// Reads what you typed ("Diet Coke two liter", "the good greek yogurt") and finds real Glenway
/// products for it, without opening search.
///
/// 1. The AI turns each typed line into a few Kroger search terms (no AI key: a simple cleanup).
/// 2. The app searches Kroger with those terms.
/// 3. The AI picks the best 3 real products and says how sure it is (no AI key: Kroger's top 3).
///
/// When the AI is sure, the best pick is applied right away and the other two stay as alternatives.
/// Otherwise nothing is applied and the item shows the three picks to tap.
@MainActor
enum ProductSuggester {
    struct Plan: Equatable {
        let line: String
        let queries: [String]
    }

    struct Pick: Equatable {
        let productId: String
        let reason: String
    }

    struct Choice: Equatable {
        let line: String
        let picks: [Pick]
        let confident: Bool
    }

    /// Suggests products for the given items in one batch (two AI calls total, however many items).
    static func suggest(for items: [GroceryItem], store: GroceryStore) async {
        let items = items.filter { $0.productId == nil && !$0.isChecked }
        guard !items.isEmpty, let loc = AppSettings.currentLocationId, AppSettings.shared.hasKroger else { return }
        let status = SuggestionStatus.shared
        for item in items { status.pending.insert(item.id) }
        defer { for item in items { status.pending.remove(item.id) } }

        let useAI = AppSettings.shared.hasAI && AppSettings.shared.smartSuggestions
        let lines = items.map(\.name)

        // 1. What to search for.
        var plans: [String: [String]] = [:]
        if useAI, let aiPlans = try? await planWithAI(lines) {
            for p in aiPlans { plans[GroceryItem.normalize(p.line)] = p.queries }
        }

        // 2. Search Kroger.
        var candidates: [UUID: [ProductSummary]] = [:]
        for item in items where !item.isDeleted {
            let queries = plans[GroceryItem.normalize(item.name)].flatMap { $0.isEmpty ? nil : $0 }
                ?? [SearchTermCleaner.clean(item.name)]
            item.suggestedQuery = queries.first
            var found: [ProductSummary] = []
            for q in queries.prefix(3) {
                guard let results = try? await KrogerClient.shared.searchProducts(q, locationId: loc, limit: 25) else { continue }
                for r in results where !found.contains(where: { $0.id == r.id }) { found.append(r) }
            }
            candidates[item.id] = found
        }

        // 3. Pick the best few.
        var choices: [String: Choice] = [:]
        if useAI {
            let withResults = items.filter { !$0.isDeleted && !(candidates[$0.id] ?? []).isEmpty }
            if !withResults.isEmpty,
               let aiChoices = try? await chooseWithAI(withResults.map { ($0.name, candidates[$0.id] ?? []) }) {
                for c in aiChoices { choices[GroceryItem.normalize(c.line)] = c }
            }
        }

        for item in items where !item.isDeleted {
            let pool = candidates[item.id] ?? []
            guard !pool.isEmpty else { item.suggestions = []; continue }
            let picked: [ProductSummary]
            let confident: Bool
            var reason: String?
            if let choice = choices[GroceryItem.normalize(item.name)] {
                picked = choice.picks.compactMap { pick in pool.first { $0.id == pick.productId } }
                confident = choice.confident
                reason = choice.picks.first?.reason
            } else {
                // No AI: keep the old behavior of taking Kroger's best match, with two alternatives.
                let ranked = SearchTermCleaner.rank(pool, for: item.name)
                picked = Array(ranked.prefix(3))
                // Sure enough to auto-apply only if no size was typed, or the top result has that size.
                confident = sizeMatches(ranked[0], item.name)
            }
            guard let best = picked.first else { item.suggestions = Array(pool.prefix(3)); continue }
            if confident && item.productId == nil {
                store.apply(best, to: item)
                item.suggestions = Array(picked.dropFirst())
            } else {
                item.suggestions = picked
            }
            item.suggestionReason = reason
        }
        store.save()
    }

    private static func sizeMatches(_ p: ProductSummary, _ line: String) -> Bool {
        guard let wanted = SearchTermCleaner.split(line).size else { return true }
        return SearchTermCleaner.size(of: p.size).contains { $0.unit == wanted.unit && abs($0.amount - wanted.amount) < 0.01 }
    }

    // MARK: AI calls

    static let planSchema: JSONValue = [
        "type": "object", "additionalProperties": false, "required": ["items"],
        "properties": ["items": ["type": "array", "items": [
            "type": "object", "additionalProperties": false, "required": ["line", "queries"],
            "properties": [
                "line": ["type": "string"],
                "queries": ["type": "array", "items": ["type": "string"]],
            ]]]],
    ]

    static let chooseSchema: JSONValue = [
        "type": "object", "additionalProperties": false, "required": ["items"],
        "properties": ["items": ["type": "array", "items": [
            "type": "object", "additionalProperties": false, "required": ["line", "confident", "picks"],
            "properties": [
                "line": ["type": "string"],
                "confident": ["type": "boolean"],
                "picks": ["type": "array", "items": [
                    "type": "object", "additionalProperties": false, "required": ["product_id", "reason"],
                    "properties": ["product_id": ["type": "string"], "reason": ["type": "string"]],
                ]],
            ]]]],
    ]

    static let planPrompt = """
    You turn lines from a grocery list into searches for the Kroger product search API. For each line, give 1 to 3 \
    short search terms (1 to 4 words) most likely to find the product the shopper means: brand and product only. \
    Never put a size, quantity, count or unit in a search term: Kroger search returns nothing for "Diet Coke 2 liter" \
    but finds it under "Diet Coke", and the size is chosen from the results later. Spell brands correctly and drop \
    filler words. Put the best term first; add a broader term as a backup. Copy each line back exactly in "line".
    """

    static let choosePrompt = """
    You pick real products from Kroger search results for lines on a grocery list. For each line, choose up to 3 \
    product_ids from that line's candidates only, best first. Match what the shopper wrote: brand, flavor, diet or \
    regular, and size matter most. The searches left the size out on purpose, so read each candidate's size field \
    to find the size the shopper typed (2 liter is "2 L", a dozen eggs is "12 ct"). If a size or brand isn't named, prefer the common everyday size and cheaper store \
    brand when it fits. Set confident to true only when the first pick is clearly what the shopper meant. Give each \
    pick a reason of at most 8 words. Copy each line back exactly in "line".
    """

    static func planWithAI(_ lines: [String]) async throws -> [Plan] {
        let input = JSONValue.object(["lines": .array(lines.map(JSONValue.string))]).jsonString
        let out = try await StructuredAI.complete(system: planPrompt, user: input, name: "search_plan", schema: planSchema)
        return parsePlans(out)
    }

    static func chooseWithAI(_ items: [(line: String, candidates: [ProductSummary])]) async throws -> [Choice] {
        let input = JSONValue.object(["items": .array(items.map { entry in
            .object(["line": .string(entry.line),
                     "candidates": .array(entry.candidates.map(GroceryTools.json))])
        })]).jsonString
        let out = try await StructuredAI.complete(system: choosePrompt, user: input, name: "product_picks", schema: chooseSchema)
        return parseChoices(out)
    }

    static func parsePlans(_ json: JSONValue) -> [Plan] {
        (json["items"]?.arrayValue ?? []).compactMap { entry in
            guard let line = entry["line"]?.stringValue else { return nil }
            let queries = (entry["queries"]?.arrayValue ?? []).compactMap(\.stringValue)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return Plan(line: line, queries: Array(queries.prefix(3)))
        }
    }

    static func parseChoices(_ json: JSONValue) -> [Choice] {
        (json["items"]?.arrayValue ?? []).compactMap { entry in
            guard let line = entry["line"]?.stringValue else { return nil }
            let picks = (entry["picks"]?.arrayValue ?? []).compactMap { p -> Pick? in
                guard let id = p["product_id"]?.stringValue else { return nil }
                return Pick(productId: id, reason: p["reason"]?.stringValue ?? "")
            }
            let confident: Bool
            if case .bool(let b)? = entry["confident"] { confident = b } else { confident = false }
            return Choice(line: line, picks: Array(picks.prefix(3)), confident: confident)
        }
    }
}

/// Which items are being matched right now (drives the spinner on the row).
@MainActor
@Observable
final class SuggestionStatus {
    static let shared = SuggestionStatus()
    var pending: Set<UUID> = []
}

/// Kroger's search finds nothing when the term includes a size or count ("Diet Coke 2 liter").
/// So we search with the product words only ("diet coke") and use the size to pick from the results.
enum SearchTermCleaner {
    struct Split: Equatable {
        let terms: String
        let size: Size?
    }

    /// A size like 2 liter, 12 pk, 1 gal. Units are normalized so "2L" and "2 liter" compare equal.
    struct Size: Equatable {
        let amount: Double
        let unit: String
    }

    private static let numbers: [String: Double] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
        "eight": 8, "nine": 9, "ten": 10, "twelve": 12, "half": 0.5, "dozen": 12,
    ]
    private static let units: [String: String] = [
        "l": "l", "liter": "l", "liters": "l", "litre": "l", "litres": "l", "ltr": "l",
        "gal": "gal", "gallon": "gal", "gallons": "gal",
        "oz": "oz", "ounce": "oz", "ounces": "oz", "floz": "oz",
        "lb": "lb", "lbs": "lb", "pound": "lb", "pounds": "lb",
        "pk": "pk", "pack": "pk", "packs": "pk", "ct": "ct", "count": "ct",
        "ml": "ml", "qt": "qt", "quart": "qt", "pt": "pt", "pint": "pt",
    ]
    private static let filler: Set<String> = ["a", "an", "some", "of", "the", "please", "get", "more", "bottle", "bottles", "x", "fl"]

    static func clean(_ line: String) -> String { split(line).terms }

    static func split(_ line: String) -> Split {
        let words = tokens(line)
        var size: Size?
        var keep: [String] = []
        var i = 0
        while i < words.count {
            let w = words[i]
            let amount = Double(w) ?? numbers[w]
            if let amount {
                var j = i + 1
                if j < words.count, words[j] == "fl" { j += 1 }
                if j < words.count, let unit = units[words[j]] {
                    if size == nil { size = Size(amount: amount, unit: unit) }
                    i = j + 1; continue
                }
            }
            if amount != nil || units[w] != nil || filler.contains(w) {
                i += 1; continue
            }
            keep.append(w); i += 1
        }
        let terms = keep.joined(separator: " ")
        return Split(terms: terms.isEmpty ? line : terms, size: size)
    }

    /// Reads a Kroger size string ("2 L", "12 ct / 12 fl oz", "1 gal").
    static func size(of productSize: String?) -> [Size] {
        guard let productSize else { return [] }
        let t = tokens(productSize)
        var out: [Size] = []
        for (i, w) in t.enumerated() {
            guard let amount = Double(w) ?? numbers[w] else { continue }
            var j = i + 1
            if j < t.count, t[j] == "fl" { j += 1 }
            if j < t.count, let unit = units[t[j]] { out.append(Size(amount: amount, unit: unit)) }
        }
        return out
    }

    /// Puts products whose size matches the typed size first, keeping Kroger's order otherwise.
    static func rank(_ products: [ProductSummary], for line: String) -> [ProductSummary] {
        guard let wanted = split(line).size else { return products }
        let matches = products.filter { p in size(of: p.size).contains { $0.unit == wanted.unit && abs($0.amount - wanted.amount) < 0.01 } }
        return matches + products.filter { p in !matches.contains { $0.id == p.id } }
    }

    private static func tokens(_ text: String) -> [String] {
        var words = text.lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "/", with: " ")
            .split(whereSeparator: { $0 == " " || $0 == "," })
            .map(String.init)
        // "2l" / "12oz" -> "2", "l"
        words = words.flatMap { w -> [String] in
            if w.range(of: #"^\d+(\.\d+)?[a-z]+$"#, options: .regularExpression) != nil {
                let digits = w.prefix(while: { $0.isNumber || $0 == "." })
                return [String(digits), String(w.dropFirst(digits.count))]
            }
            return [w]
        }
        return words
    }
}

/// One-shot JSON answer from whichever AI provider is chosen in Settings.
@MainActor
enum StructuredAI {
    static func complete(system: String, user: String, name: String, schema: JSONValue) async throws -> JSONValue {
        let settings = AppSettings.shared
        switch settings.aiProvider {
        case .openAI:
            guard !settings.openAIKey.isEmpty else { throw AssistantError.missingKey("OpenAI") }
            let body: JSONValue = .object([
                "model": .string(settings.openAIModel),
                "instructions": .string(system),
                "input": .string(user),
                "store": false,
                "text": ["format": ["type": "json_schema", "name": .string(name), "schema": schema, "strict": true]],
            ])
            let response = try await HTTP.postJSON(URL(string: "https://api.openai.com/v1/responses")!,
                                                   headers: ["Authorization": "Bearer \(settings.openAIKey)"], body: body)
            let text = (response["output"]?.arrayValue ?? [])
                .filter { $0["type"]?.stringValue == "message" }
                .flatMap { $0["content"]?.arrayValue ?? [] }
                .compactMap { $0["text"]?.stringValue }
                .joined()
            guard let json = JSONValue.parse(text) else { throw AssistantError.refused }
            return json

        case .anthropic:
            guard !settings.anthropicKey.isEmpty else { throw AssistantError.missingKey("Anthropic") }
            let body: JSONValue = .object([
                "model": .string(settings.anthropicModel),
                "max_tokens": 8000,
                "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
                "fallbacks": "default",
                "system": .string(system),
                "messages": [["role": "user", "content": .string(user)]],
            ])
            let response = try await HTTP.postJSON(URL(string: "https://api.anthropic.com/v1/messages")!, headers: [
                "x-api-key": settings.anthropicKey,
                "anthropic-version": "2026-10-21",
                "anthropic-beta": "server-side-fallback-2026-07-01",
            ], body: body)
            if response["stop_reason"]?.stringValue == "refusal" { throw AssistantError.refused }
            let text = (response["content"]?.arrayValue ?? [])
                .filter { $0["type"]?.stringValue == "text" }
                .compactMap { $0["text"]?.stringValue }
                .joined()
            guard let json = JSONValue.parse(text) else { throw AssistantError.refused }
            return json
        }
    }
}
