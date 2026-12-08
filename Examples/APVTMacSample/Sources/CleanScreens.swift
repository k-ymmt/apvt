import SwiftUI

// Screens built the way they should be: apvt must report nothing here.

struct SettingsScreen: View {
    @State private var notifications = true
    @State private var menuBar = false
    @State private var theme = "System"
    @State private var count = 3
    @State private var name = ""

    var body: some View {
        Form {
            Section("General") {
                Toggle("Notifications", isOn: $notifications)
                    .accessibilityIdentifier("notifications")
                Toggle("Show in menu bar", isOn: $menuBar)
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("menu-bar")
                Picker("Theme", selection: $theme) {
                    ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) }
                }
                Stepper("Items per page: \(count)", value: $count, in: 1...10)
            }
            Section {
                TextField("Display name", text: $name)
                    .accessibilityIdentifier("display-name")
                Button("Save changes") {}
            } footer: {
                Text("Your display name is shown to everyone in your team, including people who join later.")
            }
        }
        .formStyle(.grouped)
    }
}

struct FeedScreen: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Wraps at the hyphen: correct, and must not read as squeezed.
                Text("Alexandra Montgomery-Williamson")
                    .font(.headline)
                    .frame(width: 140, alignment: .leading)
                    .padding(.horizontal)
                    .accessibilityIdentifier("author")
                if #available(macOS 26.0, *) {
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
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(["All", "Design", "Engineering", "Marketing", "Sales", "Support", "Research", "Operations", "Finance"], id: \.self) { tag in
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
                            Text("A short summary of the post that wraps onto a second line when it needs to, and is cut after the second.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.horizontal)
                }
            }
            .padding(.vertical)
        }
    }
}
