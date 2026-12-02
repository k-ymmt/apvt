import SwiftUI

struct OrdersView: View {
    @StateObject private var store = OrderStore()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                CourierBanner(distance: store.courierDistance)
                Toggle("Prices include tax", isOn: $store.includeTax)
                    .accessibilityIdentifier("tax-toggle")
                SpendingSummary(store: store)
                Text("Recent orders")
                    .font(.headline)
                VStack(spacing: 10) {
                    ForEach(store.orders) { order in
                        OrderRow(store: store, order: order)
                        Divider()
                    }
                }
            }
            .padding()
        }
        .task { await store.startTracking() }
    }
}

struct CourierBanner: View {
    let distance: Double

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "bicycle")
                .font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text("Order #10482 is on its way")
                    .font(.subheadline.weight(.semibold))
                Text("Courier \(distance, specifier: "%.2f") km away")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("courier-distance")
            }
            Spacer()
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.blue.opacity(0.12)))
    }
}

struct SpendingSummary: View {
    @ObservedObject var store: OrderStore

    var body: some View {
        let factor = store.includeTax ? 1 + OrderStore.taxRate : 1
        let amounts = store.history.map { $0.amount * factor }.sorted()
        let total = amounts.reduce(0, +)
        let median = amounts[amounts.count / 2]
        let p90 = amounts[amounts.count * 9 / 10]
        var byCategory: [String: Double] = [:]
        for order in store.history { byCategory[order.category, default: 0] += order.amount * factor }
        let top = byCategory.max { $0.value < $1.value }!
        return VStack(alignment: .leading, spacing: 6) {
            Text("Your spending this year")
                .font(.headline)
            summaryRow("Total", total.currency)
            summaryRow("Orders", amounts.count.formatted())
            summaryRow("Median order", median.currency)
            summaryRow("90th percentile", p90.currency)
            summaryRow("Top category", "\(top.key) · \(top.value.currency)")
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
    }

    private func summaryRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .monospacedDigit()
        }
        .font(.subheadline)
    }
}

struct OrderRow: View {
    @ObservedObject var store: OrderStore
    let order: Order

    var body: some View {
        let price = store.includeTax ? order.amount * (1 + OrderStore.taxRate) : order.amount
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.brown.opacity(0.3))
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(order.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text("\(order.number) · \(order.date.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(order.status)
                    .font(.caption)
                    .foregroundStyle(order.status == "Delivered" ? .green : .orange)
            }
            Spacer()
            Text(price.currency)
                .font(.subheadline.monospacedDigit())
        }
    }
}
