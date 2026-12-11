import SwiftUI

/// A sample app whose screens hold the layout mistakes an AI agent tends to make.
/// Every defect is planted on purpose; `Examples/APVTSample/README.md` lists them.
///
/// `-screen <name>` opens one screen directly (e.g. `simctl launch … -screen pricing`).
@main
struct APVTSampleApp: App {
    var body: some Scene {
        WindowGroup {
            RootView(initial: Screen(rawValue: UserDefaults.standard.string(forKey: "screen") ?? ""))
        }
    }
}

enum Screen: String, CaseIterable, Identifiable {
    case profile, pricing, badge, header, form, divider, uikit, settings, feed, network, trouble, perf, keys, shake

    var id: String { rawValue }

    var title: String {
        switch self {
        case .profile: "Profile card"
        case .pricing: "Pricing columns"
        case .badge: "Badge and clipped text"
        case .header: "Header under the status bar"
        case .form: "Form"
        case .divider: "Dividers in rows"
        case .uikit: "UIKit Auto Layout"
        case .settings: "Settings (clean)"
        case .feed: "Feed (clean)"
        case .network: "Network (clean once loaded)"
        case .trouble: "Trouble (hangs and crashes)"
        case .perf: "Perf (slow and wasted bodies)"
        case .keys: "Keys (shortcuts and modifier taps)"
        case .shake: "Shake (motion events)"
        }
    }

    @MainActor @ViewBuilder var view: some View {
        switch self {
        case .profile: ProfileScreen()
        case .pricing: PricingScreen()
        case .badge: BadgeScreen()
        case .header: HeaderScreen()
        case .form: FormScreen()
        case .divider: DividerScreen()
        case .uikit: UIKitScreen().ignoresSafeArea(edges: .bottom)
        case .settings: SettingsScreen()
        case .feed: FeedScreen()
        case .network: NetworkScreen()
        case .trouble: TroubleScreen()
        case .perf: PerfScreen()
        case .keys: KeysScreen()
        case .shake: ShakeScreen()
        }
    }
}

struct RootView: View {
    let initial: Screen?

    var body: some View {
        if let initial {
            NavigationStack {
                initial.view.navigationTitle(initial.title).navigationBarTitleDisplayMode(.inline)
            }
        } else {
            NavigationStack {
                List(Screen.allCases) { screen in
                    NavigationLink(screen.title) {
                        screen.view.navigationTitle(screen.title).navigationBarTitleDisplayMode(.inline)
                    }
                }
                .navigationTitle("APVT Sample")
            }
        }
    }
}
