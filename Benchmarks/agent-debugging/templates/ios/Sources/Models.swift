import Foundation

struct CartItem: Identifiable {
    let id = UUID()
    let name: String
    let variant: String
    let price: Decimal
    var quantity: Int
    let onSale: Bool
}

extension CartItem {
    static let sample: [CartItem] = [
        CartItem(name: "Organic Ethiopian Yirgacheffe Coffee Beans", variant: "1 kg · Whole bean", price: 34.50, quantity: 1, onSale: true),
        CartItem(name: "Ceramic Pour-Over Dripper", variant: "White", price: 22.00, quantity: 1, onSale: false),
        CartItem(name: "Paper Filters", variant: "100 pack", price: 6.99, quantity: 2, onSale: false),
    ]
}

extension Decimal {
    var currency: String { formatted(.currency(code: "USD")) }
}
