import OSLog
import SwiftUI

/// A screen that loads its content over HTTP, for `apvt net` and `apvt logs`. Clean as it is
/// (apvt must report nothing once it has loaded); `apvt net rewrite` makes the content long,
/// empty or failing to see how the layout copes.
///
/// It reads `<base>/profile.json` and `<base>/feed.json`; the base is `-api <url>`, by default
/// `http://localhost:18765` (`python3 -m http.server 18765` in `Examples/api`).
struct NetworkScreen: View {
    struct Profile: Decodable { var name: String; var bio: String }
    struct Item: Decodable, Identifiable { var id: Int; var title: String; var price: Double }
    struct Feed: Decodable { var items: [Item] }

    @State private var profile: Profile?
    @State private var items: [Item] = []
    @State private var failure: String?
    private let log = Logger(subsystem: "dev.apvt.sample", category: "network")
    private var base: String { UserDefaults.standard.string(forKey: "api") ?? "http://localhost:18765" }

    var body: some View {
        List {
            Section {
                if let profile {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(profile.name).font(.title2.bold()).lineLimit(1).accessibilityIdentifier("profile-name")
                        Text(profile.bio).font(.subheadline).foregroundStyle(.secondary)
                    }
                } else if let failure {
                    Text(failure).foregroundStyle(.red).accessibilityIdentifier("error")
                } else {
                    ProgressView()
                }
            }
            Section("Items") {
                ForEach(items) { item in
                    HStack {
                        Text(item.title).lineLimit(1)
                        Spacer()
                        Text(item.price, format: .currency(code: "USD")).monospacedDigit()
                    }
                }
            }
            Button("Reload") { Task { await load() } }.accessibilityIdentifier("reload")
        }
        .task { await load() }
    }

    func load() async {
        failure = nil
        do {
            profile = try await fetch(Profile.self, "profile.json")
            items = try await fetch(Feed.self, "feed.json").items
            print("loaded \(items.count) items")
        } catch {
            log.error("loading failed: \(String(describing: error), privacy: .public)")
            failure = "Could not load: \(error.localizedDescription)"
        }
    }

    func fetch<T: Decodable>(_ type: T.Type, _ path: String) async throws -> T {
        let url = URL(string: "\(base)/\(path)")!
        log.info("GET \(url.absoluteString, privacy: .public)")
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) from \(path)"])
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
