import SwiftUI

// MARK: - Trouble
// Not a layout screen: buttons that hang the main thread or crash the app, to try
// `apvt logs --level hang` and `apvt crash`.

struct TroubleScreen: View {
    @State private var items = [1, 2, 3]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Each button breaks the app on purpose.")
            Button("Freeze for 2 seconds") { freeze() }
                .accessibilityIdentifier("freeze")
            Button("Crash: index out of range") { print("about to read item 5"); _ = items[5] }
                .accessibilityIdentifier("crash-swift")
            Button("Crash: NSException") { NSArray(array: items).object(at: 7) }
                .accessibilityIdentifier("crash-objc")
            Spacer()
        }
        .padding()
    }

    func freeze() {
        // Work done on the main thread that should not be: a hang.
        let end = Date().addingTimeInterval(2)
        var n = 0
        while Date() < end { n &+= 1 }
        print("froze for 2 s (\(n) loops)")
    }
}
