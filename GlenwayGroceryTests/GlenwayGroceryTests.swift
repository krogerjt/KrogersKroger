import XCTest
@testable import GlenwayGrocery

final class KrogerDecodingTests: XCTestCase {
    func testDecodesProductWithPriceAndAisle() throws {
        let json = """
        {"data":[{"productId":"0001111041700","brand":"Kroger","description":"Kroger 2% Reduced Fat Milk",
          "images":[{"perspective":"front","featured":true,"sizes":[{"size":"medium","url":"https://example.com/m.jpg"}]}],
          "items":[{"itemId":"0001111041700","size":"1 gal","price":{"regular":3.49,"promo":2.99},
                    "inventory":{"stockLevel":"HIGH"}}],
          "aisleLocations":[{"description":"DAIRY","number":"28","side":"L","shelfNumber":"2"}]}]}
        """
        let resp = try JSONDecoder().decode(KrogerProductsResponse.self, from: Data(json.utf8))
        let p = ProductSummary(resp.data[0])
        XCTAssertEqual(p.name, "Kroger 2% Reduced Fat Milk")
        XCTAssertEqual(p.unitPrice, 2.99)
        XCTAssertTrue(p.isOnSale)
        XCTAssertEqual(p.aisle?.number, 28)
        XCTAssertEqual(p.aisle?.label, "Dairy")
        XCTAssertEqual(p.imageURL?.absoluteString, "https://example.com/m.jpg")
    }

    func testAisleNumberCanBeAnInteger() throws {
        let json = #"{"description":"AISLE 7","number":7}"#
        let loc = try JSONDecoder().decode(KrogerAisleLocation.self, from: Data(json.utf8))
        XCTAssertEqual(ProductSummary.aisle(from: loc).number, 7)
    }

    func testZeroPromoIsNotASale() {
        let p = ProductSummary(id: "1", name: "Eggs", regularPrice: 2.5, promoPrice: 0)
        XCTAssertFalse(p.isOnSale)
        XCTAssertEqual(p.unitPrice, 2.5)
    }
}

final class AisleSorterTests: XCTestCase {
    func testWalkingOrder() {
        let bread = GroceryItem(name: "Bread"); bread.aisleLabel = "Bakery"
        let cereal = GroceryItem(name: "Cereal"); cereal.aisleLabel = "Aisle 9"; cereal.aisleNumber = 9
        let soup = GroceryItem(name: "Soup"); soup.aisleLabel = "Aisle 4"; soup.aisleNumber = 4
        let mystery = GroceryItem(name: "Mystery")
        let done = GroceryItem(name: "Apples"); done.isChecked = true
        let titles = AisleSorter.sections(for: [mystery, cereal, done, soup, bread]).map(\.title)
        XCTAssertEqual(titles, ["Bakery", "Aisle 4", "Aisle 9", "Unknown aisle", "In the cart"])
    }
}

final class QuickAddParserTests: XCTestCase {
    func testSplitsAndReadsQuantities() {
        XCTAssertEqual(QuickAddParser.split("eggs, 2 milk, mac and cheese"), [
            .init(name: "eggs", quantity: 1), .init(name: "milk", quantity: 2), .init(name: "mac and cheese", quantity: 1),
        ])
        XCTAssertEqual(QuickAddParser.split("3x yogurt"), [.init(name: "yogurt", quantity: 3)])
    }
}

final class PredictionTests: XCTestCase {
    func testSuggestsItemBoughtEveryWeek() {
        let now = Date()
        let day: TimeInterval = 86_400
        let history = [21.0, 14.0, 7.0].map { PurchaseRecord(name: "Milk", productId: nil, price: 3, quantity: 1, date: now - $0 * day) }
        let s = Predictions.suggestions(history: history, onList: [], now: now)
        XCTAssertEqual(s.first?.name, "Milk")
        XCTAssertEqual(s.first?.everyDays, 7)
        XCTAssertTrue(Predictions.suggestions(history: history, onList: ["milk"], now: now).isEmpty)
    }
}

final class SearchTermCleanerTests: XCTestCase {
    func testSearchesWithoutSizeAndKeepsSizeForPicking() {
        let diet = SearchTermCleaner.Split(terms: "diet coke", size: .init(amount: 2, unit: "l"))
        XCTAssertEqual(SearchTermCleaner.split("Diet Coke two liter"), diet)
        XCTAssertEqual(SearchTermCleaner.split("diet coke 2L"), diet)
        XCTAssertEqual(SearchTermCleaner.split("Diet Coke 2 liter bottle"), diet)
        XCTAssertEqual(SearchTermCleaner.split("a gallon of 2% milk").terms, "2% milk")
        XCTAssertEqual(SearchTermCleaner.split("orange juice 52 fl oz").size, .init(amount: 52, unit: "oz"))
        XCTAssertEqual(SearchTermCleaner.split("some bananas"), .init(terms: "bananas", size: nil))
    }

    func testPutsTypedSizeFirst() {
        let can = ProductSummary(id: "1", name: "Diet Coke Soda Cans", size: "12 ct / 12 fl oz")
        let bottle = ProductSummary(id: "2", name: "Diet Coke Soda", size: "2 L")
        XCTAssertEqual(SearchTermCleaner.rank([can, bottle], for: "Diet Coke two liter").map(\.id), ["2", "1"])
        XCTAssertEqual(SearchTermCleaner.rank([can, bottle], for: "Diet Coke").map(\.id), ["1", "2"])
    }
}

@MainActor
final class ProductSuggesterTests: XCTestCase {
    func testParsesSearchPlan() {
        let json = JSONValue.parse(#"{"items":[{"line":"Diet Coke two liter","queries":["Diet Coke 2 liter"," ","Coca-Cola diet 2 l","x","y"]}]}"#)!
        let plans = ProductSuggester.parsePlans(json)
        XCTAssertEqual(plans, [.init(line: "Diet Coke two liter", queries: ["Diet Coke 2 liter", "Coca-Cola diet 2 l", "x"])])
    }

    func testParsesPicksAndConfidence() {
        let json = JSONValue.parse(#"{"items":[{"line":"eggs","confident":false,"picks":[{"product_id":"1","reason":"store brand dozen"},{"product_id":"2","reason":"cage free"}]}]}"#)!
        let choices = ProductSuggester.parseChoices(json)
        XCTAssertEqual(choices.first?.picks.map(\.productId), ["1", "2"])
        XCTAssertEqual(choices.first?.confident, false)
    }

    func testSuggestionsSurviveSaving() {
        let item = GroceryItem(name: "Diet Coke two liter")
        item.suggestions = [ProductSummary(id: "0004900002891", name: "Diet Coke Soda", size: "2 L",
                                           imageURL: URL(string: "https://example.com/a.jpg"), regularPrice: 3.49,
                                           aisle: AisleInfo(label: "Aisle 10", number: 10))]
        XCTAssertEqual(item.suggestions.first?.name, "Diet Coke Soda")
        XCTAssertEqual(item.suggestions.first?.aisle?.number, 10)
        item.suggestions = []
        XCTAssertNil(item.suggestionsData)
    }
}
