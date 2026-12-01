import UIKit

final class OrderDetailViewController: UIViewController {
    private let order = Order.sample

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let status = StatusBanner(text: order.status, detail: order.statusDetail)

        let addressTitle = UILabel()
        addressTitle.text = "Shipping address"
        addressTitle.font = .preferredFont(forTextStyle: .headline)

        let address = UILabel()
        address.text = order.address
        address.font = .preferredFont(forTextStyle: .body)
        address.numberOfLines = 0

        let card = UIView()
        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 12
        card.clipsToBounds = true

        let itemsLabel = UILabel()
        itemsLabel.text = order.itemsSummary
        itemsLabel.font = .preferredFont(forTextStyle: .subheadline)
        itemsLabel.accessibilityIdentifier = "items"

        let giftNote = UILabel()
        giftNote.text = order.giftNote
        giftNote.font = .preferredFont(forTextStyle: .footnote)
        giftNote.textColor = .secondaryLabel
        giftNote.numberOfLines = 0
        giftNote.accessibilityIdentifier = "gift-note"

        let totalLabel = UILabel()
        totalLabel.text = "Total paid"
        totalLabel.font = .preferredFont(forTextStyle: .headline)
        let totalValue = UILabel()
        totalValue.text = order.total
        totalValue.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        totalValue.accessibilityIdentifier = "total"

        let trackButton = UIButton(configuration: .filled())
        trackButton.configuration?.title = "Track package"
        trackButton.accessibilityIdentifier = "track"

        let helpButton = UIButton(configuration: .plain())
        helpButton.configuration?.title = "Need help with this order?"
        helpButton.accessibilityIdentifier = "help"

        for v in [status, addressTitle, address, card, totalLabel, totalValue, trackButton, helpButton] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        for v in [itemsLabel, giftNote] {
            v.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(v)
        }

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            status.topAnchor.constraint(equalTo: guide.topAnchor, constant: 16),
            status.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            status.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),

            addressTitle.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 24),
            addressTitle.leadingAnchor.constraint(equalTo: status.leadingAnchor),
            address.topAnchor.constraint(equalTo: addressTitle.bottomAnchor, constant: 6),
            address.leadingAnchor.constraint(equalTo: status.leadingAnchor),
            address.trailingAnchor.constraint(equalTo: status.trailingAnchor),

            card.topAnchor.constraint(equalTo: address.bottomAnchor, constant: 24),
            card.leadingAnchor.constraint(equalTo: status.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: status.trailingAnchor),
            card.heightAnchor.constraint(equalToConstant: 64),
            itemsLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            itemsLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            itemsLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            giftNote.topAnchor.constraint(equalTo: itemsLabel.bottomAnchor, constant: 18),
            giftNote.leadingAnchor.constraint(equalTo: itemsLabel.leadingAnchor),
            giftNote.trailingAnchor.constraint(equalTo: itemsLabel.trailingAnchor),

            totalLabel.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 20),
            totalLabel.leadingAnchor.constraint(equalTo: status.leadingAnchor),
            totalValue.centerYAnchor.constraint(equalTo: totalLabel.centerYAnchor),
            totalValue.leadingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -84),
            totalValue.widthAnchor.constraint(equalToConstant: 80),

            trackButton.leadingAnchor.constraint(equalTo: status.leadingAnchor),
            trackButton.trailingAnchor.constraint(equalTo: status.trailingAnchor),
            trackButton.heightAnchor.constraint(equalToConstant: 50),
            trackButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -24),
            helpButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            helpButton.bottomAnchor.constraint(equalTo: trackButton.topAnchor, constant: -8),
        ])
    }
}

final class StatusBanner: UIView {
    init(text: String, detail: String) {
        super.init(frame: .zero)
        backgroundColor = .systemGreen.withAlphaComponent(0.15)
        layer.cornerRadius = 12

        let icon = UIImageView(image: UIImage(systemName: "shippingbox.fill"))
        icon.tintColor = .systemGreen
        let title = UILabel()
        title.text = text
        title.font = .preferredFont(forTextStyle: .headline)
        title.accessibilityIdentifier = "status"
        let subtitle = UILabel()
        subtitle.text = detail
        subtitle.font = .preferredFont(forTextStyle: .subheadline)
        subtitle.accessibilityIdentifier = "status-detail"

        for v in [icon, title, subtitle] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 28),
            icon.heightAnchor.constraint(equalToConstant: 28),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.widthAnchor.constraint(equalToConstant: 220),
            subtitle.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            title.heightAnchor.constraint(equalToConstant: 22),
            title.heightAnchor.constraint(equalToConstant: 30),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
