import SwiftUI
import SwiftData

struct ChatMessage: Identifiable, Equatable {
    enum Role { case user, assistant, error }
    let id = UUID()
    let role: Role
    let text: String
}

struct AssistantScreen: View {
    @Environment(\.modelContext) private var context
    @State private var settings = AppSettings.shared
    @State private var messages: [ChatMessage] = []
    @State private var draft = ""
    @State private var thinking = false
    @State private var openAI = OpenAIProvider()
    @State private var claude = ClaudeProvider()

    private let starters = [
        "What's on sale this week that I usually buy?",
        "Plan 4 dinners under $40 and add the ingredients",
        "Add what I'm running low on",
        "Find the cheapest coffee per ounce",
    ]

    private var provider: AssistantProvider { settings.aiProvider == .openAI ? openAI : claude }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if messages.isEmpty {
                            Text("Ask about prices, plan meals, or tell me what to add. I can search the Glenway Kroger and edit your list.")
                                .foregroundStyle(.secondary)
                            ForEach(starters, id: \.self) { s in
                                Button(s) { send(s) }.buttonStyle(.bordered)
                            }
                        }
                        ForEach(messages) { m in Bubble(message: m).id(m.id) }
                        if thinking { ProgressView().padding(.leading) }
                    }
                    .padding()
                }
                .onChange(of: messages) { _, new in
                    if let last = new.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    TextField("Ask the assistant", text: $draft, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                    Button { send(draft) } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || thinking)
                }
                .padding()
                .background(.bar)
            }
            .navigationTitle("Assistant")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New chat") { messages = []; openAI.reset(); claude.reset() }
                        .disabled(messages.isEmpty)
                }
            }
        }
    }

    private func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !thinking else { return }
        draft = ""
        messages.append(ChatMessage(role: .user, text: t))
        thinking = true
        let tools = GroceryTools(store: GroceryStore(context: context))
        Task {
            defer { thinking = false }
            do {
                let reply = try await provider.send(t, tools: tools)
                messages.append(ChatMessage(role: .assistant, text: reply))
            } catch {
                messages.append(ChatMessage(role: .error, text: error.localizedDescription))
            }
        }
    }
}

private struct Bubble: View {
    let message: ChatMessage
    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 40) }
            Text(LocalizedStringKey(message.text))
                .padding(10)
                .background(background, in: RoundedRectangle(cornerRadius: 14))
                .foregroundStyle(message.role == .user ? .white : .primary)
                .textSelection(.enabled)
            if message.role != .user { Spacer(minLength: 40) }
        }
    }

    private var background: Color {
        switch message.role {
        case .user: return .accentColor
        case .assistant: return Color.secondary.opacity(0.15)
        case .error: return Color.red.opacity(0.15)
        }
    }
}
