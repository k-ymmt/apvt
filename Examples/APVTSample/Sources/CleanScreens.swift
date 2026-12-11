import SwiftUI

// Screens built the way they should be: apvt must report nothing here.

struct SettingsScreen: View {
    @State private var notifications = true
    @State private var theme = "System"
    @State private var count = 3
    @State private var name = ""

    var body: some View {
        Form {
            Section("General") {
                Toggle("Notifications", isOn: $notifications)
                    .accessibilityIdentifier("notifications")
                Picker("Theme", selection: $theme) {
                    ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) }
                }
                Stepper("Items per page: \(count)", value: $count, in: 1...10)
            }
            Section {
                TextField("Display name", text: $name)
                Button("Save changes") {}
            } footer: {
                Text("Your display name is shown to everyone in your team, including people who join later.")
            }
        }
    }
}

struct FeedScreen: View {
    @State private var unreadOnly = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Wraps at the hyphen: correct, and must not read as squeezed.
                Text("Alexandra Montgomery-Williamson")
                    .font(.headline)
                    .frame(width: 180, alignment: .leading)
                    .padding(.horizontal)
                    .accessibilityIdentifier("author")
                if #available(iOS 26.0, *) {
                    // SwiftUI lays out a text with a line height, and a selectable one, with
                    // TextKit 2, and records no font for it: a one-character text in a taller
                    // line must not read as a larger font that does not fit (squeezed).
                    HStack(spacing: 12) {
                        Text("7")
                            .lineHeight(.multiple(factor: 1.6))
                            .accessibilityIdentifier("post-count")
                        Text("posts this week")
                            .lineHeight(.multiple(factor: 1.6))
                        Grid(horizontalSpacing: 12) {
                            GridRow { Text("a"); Text("1"); Text("値") }
                        }
                        .font(.system(size: 15))
                        .lineHeight(.multiple(factor: 1.6))
                        .textSelection(.enabled)
                    }
                    .padding(.horizontal)
                }
                // SwiftUI cannot encode a NavigationLink outside a List: with one on the screen it
                // answers an error for all of it, and the agent reads it in parts. The switch
                // is drawn 2pt wider than SwiftUI's own frame for it: not an overlap.
                HStack {
                    NavigationLink { Text("All posts") } label: { Text("All posts").frame(minHeight: 44) }
                        .accessibilityIdentifier("all-posts")
                    Spacer()
                    Toggle("Unread only", isOn: $unreadOnly).fixedSize()
                }
                .padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(["All", "Design", "Engineering", "Marketing", "Sales", "Support", "Research"], id: \.self) { tag in
                            Text(tag)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.blue.opacity(0.15)))
                        }
                    }
                    .padding(.horizontal)
                }
                ForEach(1..<26) { i in
                    HStack(alignment: .top, spacing: 12) {
                        RoundedRectangle(cornerRadius: 8).fill(.gray.opacity(0.3)).frame(width: 64, height: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Post number \(i) with a title that can be fairly long")
                                .font(.headline)
                            Text("A short summary of the post that wraps onto a second line when it needs to.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }
}
