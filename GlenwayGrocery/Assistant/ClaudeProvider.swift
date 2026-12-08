import Foundation

/// Anthropic Messages API over raw HTTP (there is no official Swift SDK).
/// Keeps the full message history locally and echoes assistant content back unchanged,
/// which preserves thinking and fallback blocks between turns.
@MainActor
final class ClaudeProvider: AssistantProvider {
    private let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    private var messages: [JSONValue] = []

    func reset() { messages = [] }

    func send(_ text: String, tools: GroceryTools) async throws -> String {
        let settings = AppSettings.shared
        guard !settings.anthropicKey.isEmpty else { throw AssistantError.missingKey("Anthropic") }
        let toolDefs: JSONValue = .array(GroceryTools.specs.map { (spec: ToolSpec) -> JSONValue in
            ["name": .string(spec.name), "description": .string(spec.description),
             "input_schema": spec.parameters, "strict": true]
        })
        let headers = [
            "x-api-key": settings.anthropicKey,
            "anthropic-version": "2026-10-21",
            // Server-side refusal fallback: on a safety decline the API retries on a fallback model.
            "anthropic-beta": "server-side-fallback-2026-07-01",
        ]

        let checkpoint = messages.count
        messages.append(["role": "user", "content": .string(text)])
        do {
            for _ in 0..<10 {
                let body: JSONValue = .object([
                    "model": .string(settings.anthropicModel),
                    "max_tokens": 16000,
                    "thinking": ["type": "adaptive"],
                    "output_config": ["effort": "medium"],
                    "fallbacks": "default",
                    "system": .string(GroceryTools.systemPrompt),
                    "tools": toolDefs,
                    "messages": .array(messages),
                ])
                let response = try await HTTP.postJSON(endpoint, headers: headers, body: body)
                let content = response["content"] ?? .array([])
                messages.append(["role": "assistant", "content": content])

                switch response["stop_reason"]?.stringValue {
                case "tool_use":
                    var results: [JSONValue] = []
                    for block in content.arrayValue ?? [] where block["type"]?.stringValue == "tool_use" {
                        let (out, isError) = await tools.run(name: block["name"]?.stringValue ?? "",
                                                             arguments: block["input"] ?? [:])
                        results.append(["type": "tool_result", "tool_use_id": block["id"] ?? .null,
                                        "content": .string(out), "is_error": .bool(isError)])
                    }
                    // All results go back in a single user message.
                    messages.append(["role": "user", "content": .array(results)])
                case "pause_turn":
                    continue
                case "refusal":
                    messages.removeSubrange(checkpoint...)
                    throw AssistantError.refused
                default:
                    let text = (content.arrayValue ?? [])
                        .filter { $0["type"]?.stringValue == "text" }
                        .compactMap { $0["text"]?.stringValue }
                        .joined(separator: "\n")
                    return text.isEmpty ? "Done." : text
                }
            }
            throw AssistantError.tooManySteps
        } catch {
            if messages.count > checkpoint { messages.removeSubrange(checkpoint...) }
            throw error
        }
    }
}
