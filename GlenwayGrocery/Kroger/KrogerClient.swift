import Foundation

enum KrogerError: LocalizedError {
    case missingCredentials
    case missingStore
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingCredentials: return "Add your Kroger client ID and secret in Settings."
        case .missingStore: return "Pick your store in Settings."
        case .http(let code, let body): return "Kroger API error \(code): \(body.prefix(200))"
        }
    }
}

/// Talks to Kroger's public API: product search with store price, sale price and aisle.
/// Uses the client-credentials flow; the secret lives in the Keychain, never in the binary.
actor KrogerClient {
    static let shared = KrogerClient()

    private let base = URL(string: "https://api.kroger.com/v1")!
    private var token: String?
    private var tokenExpiry = Date.distantPast
    private var cache: [String: (Date, [ProductSummary])] = [:]
    private let cacheTTL: TimeInterval = 60 * 60 * 3   // 3 hours keeps us far below 10k calls/day

    private var session: URLSession { .shared }

    // MARK: Products

    func searchProducts(_ term: String, locationId: String, limit: Int = 20) async throws -> [ProductSummary] {
        let key = "\(locationId)|\(term.lowercased())|\(limit)"
        if let entry = cache[key], Date().timeIntervalSince(entry.0) < cacheTTL { return entry.1 }
        var comps = URLComponents(url: base.appendingPathComponent("products"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "filter.term", value: term),
            URLQueryItem(name: "filter.locationId", value: locationId),
            URLQueryItem(name: "filter.limit", value: String(min(max(limit, 1), 50))),
        ]
        let resp: KrogerProductsResponse = try await get(comps.url!)
        let results = resp.data.map { ProductSummary($0) }
        cache[key] = (Date(), results)
        return results
    }

    func product(id: String, locationId: String) async throws -> ProductSummary {
        var comps = URLComponents(url: base.appendingPathComponent("products/\(id)"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "filter.locationId", value: locationId)]
        let resp: KrogerProductResponse = try await get(comps.url!)
        return ProductSummary(resp.data)
    }

    // MARK: Locations

    func locations(nearZip zip: String) async throws -> [KrogerLocation] {
        var comps = URLComponents(url: base.appendingPathComponent("locations"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "filter.zipCode.near", value: zip),
            URLQueryItem(name: "filter.chain", value: "Kroger"),
            URLQueryItem(name: "filter.limit", value: "15"),
        ]
        let resp: KrogerLocationsResponse = try await get(comps.url!)
        return resp.data
    }

    func clearCache() { cache.removeAll() }

    func resetToken() { token = nil; tokenExpiry = .distantPast }

    // MARK: Plumbing

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        var req = URLRequest(url: url)
        req.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { resetToken() }
        guard (200..<300).contains(code) else { throw KrogerError.http(code, String(decoding: data, as: UTF8.self)) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func accessToken() async throws -> String {
        if let token, Date() < tokenExpiry { return token }
        let creds = AppSettings.krogerCredentials()
        guard let id = creds.id, let secret = creds.secret, !id.isEmpty, !secret.isEmpty else {
            throw KrogerError.missingCredentials
        }
        var req = URLRequest(url: base.appendingPathComponent("connect/oauth2/token"))
        req.httpMethod = "POST"
        let basic = Data("\(id):\(secret)".utf8).base64EncodedString()
        req.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("grant_type=client_credentials&scope=product.compact".utf8)
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw KrogerError.http(code, String(decoding: data, as: UTF8.self)) }
        let t = try JSONDecoder().decode(KrogerTokenResponse.self, from: data)
        token = t.access_token
        tokenExpiry = Date().addingTimeInterval(TimeInterval(t.expires_in - 60))
        return t.access_token
    }
}
