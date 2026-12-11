import Foundation
import Observation

enum AIProvider: String, CaseIterable, Identifiable {
    case openAI = "OpenAI"
    case anthropic = "Claude"
    var id: String { rawValue }
}

/// User settings. Plain values live in UserDefaults, secrets in the Keychain.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    private let d = UserDefaults.standard

    var krogerClientId: String { didSet { d.set(krogerClientId, forKey: "krogerClientId") } }
    var krogerClientSecret: String { didSet { Keychain.set(krogerClientSecret, for: "krogerClientSecret") } }
    var locationId: String { didSet { d.set(locationId, forKey: "locationId") } }
    var storeName: String { didSet { d.set(storeName, forKey: "storeName") } }
    var storeZip: String { didSet { d.set(storeZip, forKey: "storeZip") } }
    var weeklyBudget: Double { didSet { d.set(weeklyBudget, forKey: "weeklyBudget") } }

    var aiProvider: AIProvider { didSet { d.set(aiProvider.rawValue, forKey: "aiProvider") } }
    var openAIKey: String { didSet { Keychain.set(openAIKey, for: "openAIKey") } }
    var openAIModel: String { didSet { d.set(openAIModel, forKey: "openAIModel") } }
    var anthropicKey: String { didSet { Keychain.set(anthropicKey, for: "anthropicKey") } }
    var anthropicModel: String { didSet { d.set(anthropicModel, forKey: "anthropicModel") } }
    /// Let the AI read typed items and pick real products for them.
    var smartSuggestions: Bool { didSet { d.set(smartSuggestions, forKey: "smartSuggestions") } }

    private init() {
        krogerClientId = d.string(forKey: "krogerClientId") ?? ""
        krogerClientSecret = Keychain.get("krogerClientSecret") ?? ""
        locationId = d.string(forKey: "locationId") ?? ""
        storeName = d.string(forKey: "storeName") ?? ""
        storeZip = d.string(forKey: "storeZip") ?? "45211"   // Glenway Ave, Cincinnati
        weeklyBudget = d.object(forKey: "weeklyBudget") as? Double ?? 150
        aiProvider = AIProvider(rawValue: d.string(forKey: "aiProvider") ?? "") ?? .openAI
        openAIKey = Keychain.get("openAIKey") ?? ""
        openAIModel = d.string(forKey: "openAIModel") ?? "gpt-6.2-astra"
        anthropicKey = Keychain.get("anthropicKey") ?? ""
        anthropicModel = d.string(forKey: "anthropicModel") ?? "claude-opus-5-5"
        smartSuggestions = d.object(forKey: "smartSuggestions") as? Bool ?? true
    }

    var hasKroger: Bool { !krogerClientId.isEmpty && !krogerClientSecret.isEmpty && !locationId.isEmpty }

    var hasAI: Bool {
        switch aiProvider {
        case .openAI: return !openAIKey.isEmpty
        case .anthropic: return !anthropicKey.isEmpty
        }
    }

    /// Read without touching the main actor (used by the Kroger actor).
    static func krogerCredentials() -> (id: String?, secret: String?) {
        (UserDefaults.standard.string(forKey: "krogerClientId"), Keychain.get("krogerClientSecret"))
    }

    static var currentLocationId: String? {
        let id = UserDefaults.standard.string(forKey: "locationId")
        return (id?.isEmpty ?? true) ? nil : id
    }
}
