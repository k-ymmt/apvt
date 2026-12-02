import SwiftUI

@main
struct ShopApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                switch UserDefaults.standard.string(forKey: "screen") {
                case "orders": OrdersView().navigationTitle("Orders").navigationBarTitleDisplayMode(.inline)
                default: HomeView().navigationTitle("Shop")
                }
            }
        }
    }
}

struct HomeView: View {
    var body: some View {
        List {
            NavigationLink("Orders") {
                OrdersView().navigationTitle("Orders").navigationBarTitleDisplayMode(.inline)
            }
        }
    }
}
