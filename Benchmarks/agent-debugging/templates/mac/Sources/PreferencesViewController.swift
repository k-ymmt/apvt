import AppKit

final class PreferencesViewController: NSViewController {
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 300))
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        let header = NSTextField(labelWithString: "Sync")
        header.font = .boldSystemFont(ofSize: 15)

        let folderTitle = NSTextField(labelWithString: "Download location:")
        let folderPath = NSTextField(labelWithString: "~/Documents/NoteSync/Downloads")
        folderPath.lineBreakMode = .byTruncatingMiddle
        folderPath.setAccessibilityIdentifier("folder-path")

        let chooseButton = NSButton(title: "Choose…", target: nil, action: nil)
        chooseButton.bezelStyle = .push
        chooseButton.setAccessibilityIdentifier("choose")

        let syncCheckbox = NSButton(checkboxWithTitle: "Sync automatically when the app is in the background", target: nil, action: nil)
        syncCheckbox.setAccessibilityIdentifier("sync-background")

        let intervalTitle = NSTextField(labelWithString: "Check for changes every")
        let intervalPopup = NSPopUpButton()
        intervalPopup.addItems(withTitles: ["5 minutes", "15 minutes", "Hour"])
        intervalPopup.setAccessibilityIdentifier("interval")

        let notice = NSTextField(wrappingLabelWithString: "Conflicting edits are kept as separate copies so that nothing you write is ever lost.")
        notice.textColor = .secondaryLabelColor
        notice.setAccessibilityIdentifier("notice")

        let resetButton = NSButton(title: "Reset to Defaults", target: nil, action: nil)
        resetButton.bezelStyle = .push
        resetButton.setAccessibilityIdentifier("reset")

        let applyButton = NSButton(title: "Apply", target: nil, action: nil)
        applyButton.bezelStyle = .push
        applyButton.keyEquivalent = "\r"
        applyButton.setAccessibilityIdentifier("apply")

        let all = [header, folderTitle, folderPath, chooseButton, syncCheckbox, intervalTitle, intervalPopup, notice, resetButton, applyButton]
        for v in all {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),

            folderTitle.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 16),
            folderTitle.leadingAnchor.constraint(equalTo: header.leadingAnchor),

            folderPath.firstBaselineAnchor.constraint(equalTo: folderTitle.firstBaselineAnchor),
            folderPath.leadingAnchor.constraint(equalTo: folderTitle.trailingAnchor, constant: 8),
            folderPath.widthAnchor.constraint(equalToConstant: 110),

            chooseButton.firstBaselineAnchor.constraint(equalTo: folderTitle.firstBaselineAnchor),
            chooseButton.leadingAnchor.constraint(equalTo: folderPath.trailingAnchor, constant: 150),

            syncCheckbox.topAnchor.constraint(equalTo: folderTitle.bottomAnchor, constant: 18),
            syncCheckbox.leadingAnchor.constraint(equalTo: header.leadingAnchor),

            intervalTitle.topAnchor.constraint(equalTo: syncCheckbox.bottomAnchor, constant: 14),
            intervalTitle.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            intervalPopup.firstBaselineAnchor.constraint(equalTo: intervalTitle.firstBaselineAnchor),
            intervalPopup.leadingAnchor.constraint(equalTo: intervalTitle.trailingAnchor, constant: 8),

            notice.topAnchor.constraint(equalTo: intervalTitle.bottomAnchor, constant: 16),
            notice.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            notice.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            notice.heightAnchor.constraint(equalToConstant: 16),

            applyButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            applyButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
            resetButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -60),
            resetButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
        ])
    }
}
