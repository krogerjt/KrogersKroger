import SwiftUI

struct SettingsScreen: View {
    @State private var settings = AppSettings.shared
    @State private var stores: [KrogerLocation] = []
    @State private var loadingStores = false
    @State private var storeError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Client ID", text: $settings.krogerClientId)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Client secret", text: $settings.krogerClientSecret)
                } header: { Text("Kroger API") } footer: {
                    Text("Create a free app at developer.kroger.com with the product.compact scope. The secret is stored in your Keychain.")
                }

                Section("Your store") {
                    if !settings.storeName.isEmpty {
                        LabeledContent("Selected", value: settings.storeName)
                    }
                    HStack {
                        TextField("ZIP", text: $settings.storeZip).keyboardType(.numberPad)
                        Button("Find stores") { Task { await loadStores() } }
                            .disabled(settings.krogerClientId.isEmpty || settings.krogerClientSecret.isEmpty)
                    }
                    if loadingStores { ProgressView() }
                    if let storeError { Text(storeError).font(.footnote).foregroundStyle(.red) }
                    ForEach(stores) { s in
                        Button {
                            settings.locationId = s.locationId
                            settings.storeName = [s.name, s.address?.addressLine1].compactMap { $0 }.joined(separator: ", ")
                            Task { await KrogerClient.shared.clearCache() }
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(s.name ?? "Kroger")
                                    Text(s.address?.addressLine1 ?? "").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if s.locationId == settings.locationId { Image(systemName: "checkmark") }
                                else if isGlenway(s) { Text("Glenway").font(.caption).foregroundStyle(.tint) }
                            }
                        }
                    }
                }

                Section {
                    Picker("Provider", selection: $settings.aiProvider) {
                        ForEach(AIProvider.allCases) { Text($0.rawValue).tag($0) }
                    }
                    switch settings.aiProvider {
                    case .openAI:
                        SecureField("OpenAI API key", text: $settings.openAIKey)
                        TextField("Model", text: $settings.openAIModel)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    case .anthropic:
                        SecureField("Anthropic API key", text: $settings.anthropicKey)
                        TextField("Model", text: $settings.anthropicModel)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    Toggle("Suggest products for typed items", isOn: $settings.smartSuggestions)
                } header: { Text("Assistant") } footer: {
                    Text("Keys are stored in your Keychain and sent only to the provider you pick. With suggestions on, the AI reads each item you type and picks real Glenway products for it.")
                }

                Section("Budget") {
                    Stepper(value: $settings.weeklyBudget, in: 0...1000, step: 10) {
                        LabeledContent("Weekly budget", value: settings.weeklyBudget, format: .currency(code: "USD"))
                    }
                }
            }
            .navigationTitle("Settings")
        }
    }

    private func isGlenway(_ s: KrogerLocation) -> Bool {
        (s.address?.addressLine1 ?? "").localizedCaseInsensitiveContains("glenway")
    }

    private func loadStores() async {
        loadingStores = true; storeError = nil
        defer { loadingStores = false }
        do {
            await KrogerClient.shared.resetToken()
            let found = try await KrogerClient.shared.locations(nearZip: settings.storeZip)
            stores = found.sorted { isGlenway($0) && !isGlenway($1) }
            if settings.locationId.isEmpty, let glenway = stores.first(where: isGlenway) {
                settings.locationId = glenway.locationId
                settings.storeName = [glenway.name, glenway.address?.addressLine1].compactMap { $0 }.joined(separator: ", ")
            }
        } catch {
            storeError = error.localizedDescription
        }
    }
}
