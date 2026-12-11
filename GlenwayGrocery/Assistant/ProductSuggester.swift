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
                guard let results = try? await KrogerClient.shared.searchProducts(q, locationId: loc, limit: 10) else { continue }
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
                picked = Array(pool.prefix(3))
                confident = true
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
    short search terms (2 to 5 words) most likely to find the exact product the shopper means: brand, product, and \
    size in the store's words. Write sizes as Kroger does ("2 liter", "12 pk", "1 gal", "16 oz"), spell brands \
    correctly, and drop filler words. Put the best term first. Copy each line back exactly in "line".
    """

    static let choosePrompt = """
    You pick real products from Kroger search results for lines on a grocery list. For each line, choose up to 3 \
    product_ids from that line's candidates only, best first. Match what the shopper wrote: brand, flavor, diet or \
    regular, and size matter most. If a size or brand isn't named, prefer the common everyday size and cheaper store \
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

/// No-AI fallback: makes a typed line friendlier to Kroger search ("Diet Coke two liter" -> "diet coke 2 liter").
enum SearchTermCleaner {
    private static let numbers: [String: String] = [
        "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7",
        "eight": "8", "nine": "9", "ten": "10", "twelve": "12", "half": "1/2", "dozen": "12 ct",
    ]
    private static let units: [String: String] = [
        "litre": "liter", "litres": "liter", "liters": "liter", "ltr": "liter",
        "gallon": "gal", "gallons": "gal", "ounce": "oz", "ounces": "oz",
        "pack": "pk", "packs": "pk", "pounds": "lb", "pound": "lb", "lbs": "lb",
    ]
    private static let filler: Set<String> = ["a", "an", "some", "of", "the", "please", "get", "more"]

    static func clean(_ line: String) -> String {
        var words = line.lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: { $0 == " " || $0 == "," })
            .map(String.init)
        // "2liter" / "2l" -> "2 liter"
        words = words.flatMap { w -> [String] in
            if w.range(of: #"^\d+(\.\d+)?(l|liter|litre|oz|pk|ct|lb|gal)$"#, options: .regularExpression) != nil {
                let digits = w.prefix(while: { $0.isNumber || $0 == "." })
                let unit = String(w.dropFirst(digits.count))
                return [String(digits), unit == "l" ? "liter" : unit]
            }
            return [w]
        }
        let mapped = words
            .filter { !filler.contains($0) }
            .map { numbers[$0] ?? units[$0] ?? $0 }
        let out = mapped.joined(separator: " ")
        return out.isEmpty ? line : out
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
