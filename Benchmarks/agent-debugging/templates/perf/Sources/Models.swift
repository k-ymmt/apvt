import Foundation

struct Order: Identifiable {
    let id: Int
    let number: String
    let title: String
    let date: Date
    let amount: Double
    let status: String
}

struct PastOrder {
    let category: String
    let amount: Double
    let day: Int
}

@MainActor
final class OrderStore: ObservableObject {
    @Published var orders: [Order]
    @Published var history: [PastOrder]
    @Published var includeTax = true
    /// The courier's live distance, updated 4 times a second while the screen is open.
    @Published var courierDistance = 2.40

    static let taxRate = 0.08
    static let categories = ["Coffee", "Tea", "Brewing gear", "Filters", "Mugs", "Snacks", "Gift cards"]

    init() {
        var seed: UInt64 = 42
        func next() -> UInt64 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return seed >> 33
        }
        let titles = ["Ethiopian Coffee Beans", "Ceramic Pour-Over Dripper", "Paper Filters (100)",
                      "Gooseneck Kettle", "Hand Grinder", "Sencha Green Tea", "Glass Carafe", "Espresso Cups (2)"]
        let statuses = ["Delivered", "Delivered", "Shipped", "Delivered", "Processing", "Delivered"]
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        orders = (0..<24).map { i in
            Order(id: i, number: "#\(10_482 - i)", title: titles[i % titles.count],
                  date: start.addingTimeInterval(-Double(i) * 86_400 * 3.5),
                  amount: Double(next() % 9_000 + 500) / 100, status: statuses[i % statuses.count])
        }
        history = (0..<50_000).map { _ in
            PastOrder(category: Self.categories[Int(next() % UInt64(Self.categories.count))],
                      amount: Double(next() % 20_000 + 100) / 100, day: Int(next() % 365))
        }
    }

    func startTracking() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 250_000_000)
            courierDistance = courierDistance <= 0.05 ? 2.40 : courierDistance - 0.01
        }
    }
}

extension Double {
    var currency: String { formatted(.currency(code: "USD")) }
}
