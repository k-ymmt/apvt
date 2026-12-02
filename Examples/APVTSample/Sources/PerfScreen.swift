import SwiftUI

// MARK: - Perf
// Not a layout screen: views that re-evaluate their body too often or too slowly, for
// `apvt perf`. Expected over 3 s: CounterLabel ~30 updates; ModelRow 20 instances × ~15
// updates with the same result (over-invalidation); ValueRow 0; SlowSummary ~3 updates of
// ~30 ms each, and as many slow frames. SlowHost and its button: 3 updates.

final class PerfModel: ObservableObject {
    /// Changes 5 times a second; only the header shows it.
    @Published var ticks = 0
    /// Never changes; every row shows it.
    @Published var limit = 42
}

struct PerfScreen: View {
    @StateObject private var model = PerfModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                CounterLabel()
                SlowHost()
                Text("ticks \(model.ticks)")
                ForEach(0..<20, id: \.self) { i in ModelRow(model: model, index: i) }
                ValueRow(limit: model.limit, index: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        // A loop in .task, not Timer.publish in body: a publisher made in body is subscribed to
        // anew on every evaluation, so a timer slower than the evaluations never fires.
        .task { await every(0.2) { model.ticks += 1 } }
    }
}

/// Flips the slow view once a second, or when the button is pressed.
struct SlowHost: View {
    @State private var flag = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SlowSummary(flag: flag)
            Button("Toggle the slow view") { flag.toggle() }
                .accessibilityIdentifier("toggle-slow")
        }
        .task { await every(1.0) { flag.toggle() } }
    }
}

/// Runs `action` every `seconds` until the view goes away.
@MainActor func every(_ seconds: Double, _ action: () -> Void) async {
    while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        action()
    }
}

/// Updates itself 10 times a second: expected, not a finding.
struct CounterLabel: View {
    @State private var n = 0

    var body: some View {
        Text("counter \(n)")
            .task { await every(0.1) { n += 1 } }
    }
}

/// Takes the whole model but shows only `limit`: re-evaluated on every tick for nothing.
struct ModelRow: View {
    @ObservedObject var model: PerfModel
    let index: Int

    var body: some View { Text("row \(index) limit \(model.limit)") }
}

/// Takes the value it shows: not re-evaluated when the ticks change.
struct ValueRow: View {
    let limit: Int
    let index: Int

    var body: some View { Text("value row \(index) limit \(limit)") }
}

/// Does ~30 ms of work in body: every evaluation costs a frame or two.
struct SlowSummary: View {
    let flag: Bool

    var body: some View {
        var numbers = (0..<5_000).map { _ in Int.random(in: 0..<1_000_000) }
        let start = Date()
        while Date().timeIntervalSince(start) < 0.030 {
            numbers.sort(by: >)
            numbers.shuffle()
        }
        return Text("slow summary \(flag ? "on" : "off") (\(numbers.count) numbers)")
    }
}
