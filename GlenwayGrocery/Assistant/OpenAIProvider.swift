import Foundation

/// OpenAI Responses API with function calling. Conversation state is kept server-side
/// and chained with previous_response_id.
@MainActor
final class OpenAIProvider: AssistantProvider {
    private let endpoint = URL(string: "https://api.openai.com/v1/responses")!
    private var previousResponseId: String?

    func reset() { previousResponseId = nil }

    func send(_ text: String, tools: GroceryTools) async throws -> String {
        let settings = AppSettings.shared
        guard !settings.openAIKey.isEmpty else { throw AssistantError.missingKey("OpenAI") }
        let toolDefs: JSONValue = .array(GroceryTools.specs.map { (spec: ToolSpec) -> JSONValue in
            ["type": "function", "name": .string(spec.name), "description": .string(spec.description),
             "parameters": spec.parameters, "strict": true]
        })

        var input: JSONValue = [["role": "user", "content": .string(text)]]
        for _ in 0..<10 {
            var body: [String: JSONValue] = [
                "model": .string(settings.openAIModel),
                "instructions": .string(GroceryTools.systemPrompt),
                "input": input,
                "tools": toolDefs,
            ]
            if let previousResponseId { body["previous_response_id"] = .string(previousResponseId) }
            let response = try await HTTP.postJSON(endpoint, headers: ["Authorization": "Bearer \(settings.openAIKey)"],
                                                   body: .object(body))
            previousResponseId = response["id"]?.stringValue

            let output = response["output"]?.arrayValue ?? []
            let calls = output.filter { $0["type"]?.stringValue == "function_call" }
            if calls.isEmpty {
                let text = output
                    .filter { $0["type"]?.stringValue == "message" }
                    .flatMap { $0["content"]?.arrayValue ?? [] }
                    .compactMap { part -> String? in
                        if part["type"]?.stringValue == "refusal" { return part["refusal"]?.stringValue }
                        return part["text"]?.stringValue
                    }
                    .joined(separator: "\n")
                return text.isEmpty ? "Done." : text
            }

            var results: [JSONValue] = []
            for call in calls {
                let name = call["name"]?.stringValue ?? ""
                let args = JSONValue.parse(call["arguments"]?.stringValue ?? "{}") ?? [:]
                let (out, _) = await tools.run(name: name, arguments: args)
                results.append(["type": "function_call_output",
                                "call_id": call["call_id"] ?? .null,
                                "output": .string(out)])
            }
            input = .array(results)
        }
        throw AssistantError.tooManySteps
    }
}
