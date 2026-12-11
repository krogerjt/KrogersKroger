import Foundation

// MARK: - Raw API shapes (https://api.kroger.com/v1)

struct KrogerProductsResponse: Decodable {
    let data: [KrogerProduct]
}

struct KrogerProductResponse: Decodable {
    let data: KrogerProduct
}

struct KrogerProduct: Decodable {
    let productId: String
    let upc: String?
    let brand: String?
    let description: String?
    let categories: [String]?
    let images: [KrogerImage]?
    let items: [KrogerItem]?
    let aisleLocations: [KrogerAisleLocation]?
}

struct KrogerImage: Decodable {
    let perspective: String?
    let featured: Bool?
    let sizes: [KrogerImageSize]?
}

struct KrogerImageSize: Decodable {
    let size: String?
    let url: String?
}

struct KrogerItem: Decodable {
    let itemId: String?
    let size: String?
    let price: KrogerPrice?
    let inventory: KrogerInventory?
}

struct KrogerPrice: Decodable {
    let regular: Double?
    let promo: Double?
}

struct KrogerInventory: Decodable {
    let stockLevel: String?
}

struct KrogerAisleLocation: Decodable {
    let description: String?
    let number: String?
    let side: String?
    let shelfNumber: String?
    let bayNumber: String?

    enum CodingKeys: String, CodingKey { case description, number, side, shelfNumber, bayNumber }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        description = c.flexibleString(.description)
        number = c.flexibleString(.number)
        side = c.flexibleString(.side)
        shelfNumber = c.flexibleString(.shelfNumber)
        bayNumber = c.flexibleString(.bayNumber)
    }
}

struct KrogerLocationsResponse: Decodable {
    let data: [KrogerLocation]
}

struct KrogerLocation: Decodable, Identifiable, Hashable {
    let locationId: String
    let chain: String?
    let name: String?
    let address: KrogerAddress?
    var id: String { locationId }
}

struct KrogerAddress: Decodable, Hashable {
    let addressLine1: String?
    let city: String?
    let state: String?
    let zipCode: String?
}

struct KrogerTokenResponse: Decodable {
    let access_token: String
    let expires_in: Int
}

private extension KeyedDecodingContainer {
    /// Kroger sometimes sends numbers where strings are documented; accept both.
    func flexibleString(_ key: Key) -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return String(i) }
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return String(d) }
        return nil
    }
}

// MARK: - App-level product

struct AisleInfo: Hashable, Codable {
    var label: String
    var number: Int?
    var side: String?
    var shelf: String?
}

struct ProductSummary: Identifiable, Hashable, Codable {
    let id: String
    let name: String
    let brand: String?
    let size: String?
    let imageURL: URL?
    let regularPrice: Double?
    let promoPrice: Double?
    let stockLevel: String?
    let aisle: AisleInfo?

    var unitPrice: Double? {
        if let p = promoPrice, p > 0 { return p }
        return regularPrice
    }

    var isOnSale: Bool {
        guard let r = regularPrice, let p = promoPrice, p > 0 else { return false }
        return p < r
    }

    init(id: String, name: String, brand: String? = nil, size: String? = nil, imageURL: URL? = nil,
         regularPrice: Double? = nil, promoPrice: Double? = nil, stockLevel: String? = nil, aisle: AisleInfo? = nil) {
        self.id = id; self.name = name; self.brand = brand; self.size = size; self.imageURL = imageURL
        self.regularPrice = regularPrice; self.promoPrice = promoPrice; self.stockLevel = stockLevel; self.aisle = aisle
    }

    init(_ p: KrogerProduct) {
        let item = p.items?.first
        let img = (p.images?.first(where: { $0.perspective == "front" }) ?? p.images?.first)?
            .sizes?.first(where: { $0.size == "medium" })?.url
        id = p.productId
        name = p.description ?? "Unnamed product"
        brand = p.brand
        size = item?.size
        imageURL = img.flatMap(URL.init(string:))
        regularPrice = item?.price?.regular
        promoPrice = item?.price?.promo
        stockLevel = item?.inventory?.stockLevel
        aisle = p.aisleLocations?.first.map(ProductSummary.aisle(from:))
    }

    static func aisle(from loc: KrogerAisleLocation) -> AisleInfo {
        let number = loc.number.flatMap { Int($0.filter(\.isNumber)) }
        let label = loc.description?.capitalized ?? number.map { "Aisle \($0)" } ?? "Unknown aisle"
        return AisleInfo(label: label, number: number, side: loc.side, shelf: loc.shelfNumber)
    }
}
