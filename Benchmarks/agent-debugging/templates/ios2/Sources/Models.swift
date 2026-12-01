import Foundation

struct Order {
    let status: String
    let statusDetail: String
    let address: String
    let itemsSummary: String
    let giftNote: String
    let total: String
}

extension Order {
    static let sample = Order(
        status: "Out for delivery",
        statusDetail: "Expected today between 2:00 PM and 6:00 PM",
        address: "Kazuko Tanaka\n1-2-3 Jingumae, Shibuya-ku\nTokyo 150-0001, Japan",
        itemsSummary: "3 items · Coffee beans, dripper, filters",
        giftNote: "Gift message: Happy birthday! Enjoy the coffee.",
        total: "$1,076.14"
    )
}
