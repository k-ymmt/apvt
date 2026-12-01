import SwiftUI

@main
struct ShopApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                switch UserDefaults.standard.string(forKey: "screen") {
                case "order": OrderDetailScreen().navigationTitle("Order").navigationBarTitleDisplayMode(.inline)
                default: HomeView().navigationTitle("Shop")
                }
            }
        }
    }
}

struct HomeView: View {
    var body: some View {
        List {
            NavigationLink("Order #10482") {
                OrderDetailScreen().navigationTitle("Order").navigationBarTitleDisplayMode(.inline)
            }
        }
    }
}

struct OrderDetailScreen: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> OrderDetailViewController { OrderDetailViewController() }
    func updateUIViewController(_ controller: OrderDetailViewController, context: Context) {}
}
