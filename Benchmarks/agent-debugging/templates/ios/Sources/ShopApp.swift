import SwiftUI

@main
struct ShopApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                switch UserDefaults.standard.string(forKey: "screen") {
                case "checkout": CheckoutView().navigationTitle("Checkout").navigationBarTitleDisplayMode(.inline)
                default: HomeView().navigationTitle("Shop")
                }
            }
        }
    }
}

struct HomeView: View {
    var body: some View {
        List {
            NavigationLink("Checkout") {
                CheckoutView().navigationTitle("Checkout").navigationBarTitleDisplayMode(.inline)
            }
        }
    }
}
