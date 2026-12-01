import SwiftUI

struct CheckoutView: View {
    @State private var items = CartItem.sample
    @State private var promo = ""

    private var subtotal: Decimal { items.reduce(0) { $0 + $1.price * Decimal($1.quantity) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(spacing: 12) {
                    ForEach(items) { item in
                        CartRow(item: item) { items.removeAll { $0.id == item.id } }
                        Divider()
                    }
                }
                DeliveryCard()
                PromoField(code: $promo)
                SummaryView(subtotal: subtotal)
                Button {
                } label: {
                    Text("Place order")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("place-order")
            }
            .padding()
        }
    }
}

struct CartRow: View {
    let item: CartItem
    let onRemove: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.brown.opacity(0.3))
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 4) {
                ZStack(alignment: .topLeading) {
                    Text(item.name)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize()
                    if item.onSale {
                        Text("SALE")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(.red))
                            .foregroundStyle(.white)
                            .offset(x: 48, y: 2)
                            .accessibilityIdentifier("sale-badge")
                    }
                }
                Text(item.variant)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Qty \(item.quantity)")
                    .font(.caption)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                Text((item.price * Decimal(item.quantity)).currency)
                    .font(.subheadline.monospacedDigit())
                    .accessibilityIdentifier("price")
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                }
                .frame(width: 14, height: 14)
                .accessibilityIdentifier("remove")
            }
        }
    }
}

struct DeliveryCard: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "shippingbox")
                .font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text("Standard delivery")
                    .font(.subheadline.weight(.semibold))
                Text("Arrives Tuesday, December 8 – Thursday, December 10")
                    .font(.footnote)
                    .lineLimit(1)
                    .frame(width: 170, alignment: .leading)
                    .accessibilityIdentifier("delivery-date")
            }
            Spacer()
            Text("Free")
                .font(.subheadline)
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
    }
}

struct PromoField: View {
    @Binding var code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Promo code", text: $code)
                    .textFieldStyle(.roundedBorder)
                Button("Apply") {}
                    .buttonStyle(.bordered)
            }
            Text("Promo codes cannot be combined with other offers and are applied to the subtotal before tax and shipping.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(height: 16)
                .clipped()
                .accessibilityIdentifier("promo-terms")
        }
    }
}

struct SummaryView: View {
    let subtotal: Decimal

    var body: some View {
        VStack(spacing: 8) {
            row("Subtotal", subtotal.currency)
            row("Shipping", "Free")
            row("Estimated tax", (subtotal * 0.08).currency)
            Divider()
            row("Total", (subtotal * 1.08).currency).font(.headline)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).monospacedDigit()
        }
    }
}
