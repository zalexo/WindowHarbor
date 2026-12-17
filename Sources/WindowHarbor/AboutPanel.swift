import AppKit

/// Main-thread presentation only. Creating this panel never starts Engine, AX or profile IO.
enum AboutPanel {
    /// Recognizes the Engine's matching notice for presentation only, never save admission.
    static func shouldOfferSave(status: String) -> Bool {
        status.hasPrefix("Could not match ") && status.contains("windows to saved layouts")
    }

    static func make(shortVersion: String, buildNumber: String, status: String,
                     displayCount: Int, trusted: Bool, windowCountDescription: String = "Waiting for first scan",
                     spaceMetadataDescription: String = "Not yet read", target: AnyObject,
                     openProfiles: Selector, close: Selector,
                     savePositions: Selector? = nil, canSavePositions: Bool = true) -> NSPanel {
        let width: CGFloat = 600
        let margin: CGFloat = 24
        let bodyWidth = width - 2 * margin
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 16
        root.translatesAutoresizingMaskIntoConstraints = false
        root.widthAnchor.constraint(equalToConstant: bodyWidth).isActive = true

        func addSection(_ view: NSView) {
            root.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }
        func label(_ text: String, font: NSFont, width: CGFloat) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: text)
            field.font = font
            field.maximumNumberOfLines = 0
            field.preferredMaxLayoutWidth = width
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.setContentCompressionResistancePriority(.required, for: .vertical)
            return field
        }
        func separator() -> NSBox {
            let line = NSBox()
            line.boxType = .separator
            return line
        }

        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 16
        let icon = NSImageView()
        let symbol = NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: "WindowHarbor")
        icon.image = symbol?.withSymbolConfiguration(.init(pointSize: 42, weight: .medium)) ?? symbol
        icon.contentTintColor = .controlAccentColor
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 56),
                                     icon.heightAnchor.constraint(equalToConstant: 56)])
        let headingWidth = bodyWidth - 56 - header.spacing
        let headings = NSStackView()
        headings.orientation = .vertical
        headings.alignment = .leading
        headings.spacing = 4
        headings.widthAnchor.constraint(equalToConstant: headingWidth).isActive = true
        let title = label("WindowHarbor \(shortVersion) (Build \(buildNumber))",
                          font: .systemFont(ofSize: 18, weight: .semibold), width: headingWidth)
        let subtitle = label("Native macOS multi-monitor window layout manager",
                             font: .systemFont(ofSize: 13), width: headingWidth)
        subtitle.textColor = .secondaryLabelColor
        for field in [title, subtitle] {
            headings.addArrangedSubview(field)
            field.widthAnchor.constraint(equalTo: headings.widthAnchor).isActive = true
        }
        header.addArrangedSubview(icon)
        header.addArrangedSubview(headings)
        addSection(header)
        addSection(separator())

        let rows = [
            ("Status:", status, "about.status"),
            ("Active displays:", "\(displayCount)", "about.displays"),
            ("Windows:", windowCountDescription, "about.windows"),
            ("Spaces data:", spaceMetadataDescription, "about.spaces"),
            ("Accessibility permission:", trusted ? "Granted" : "Required", "about.accessibility"),
            ("Profiles storage:", "~/Library/Application Support/WindowHarbor", "about.storage")
        ]
        let keys = rows.map { row -> NSTextField in
            let field = NSTextField(labelWithString: row.0)
            field.font = .systemFont(ofSize: 13, weight: .medium)
            field.textColor = .secondaryLabelColor
            field.alignment = .right
            field.setContentCompressionResistancePriority(.required, for: .horizontal)
            return field
        }
        let keyWidth = ceil(keys.map { $0.intrinsicContentSize.width }.max() ?? 0)
        let gap: CGFloat = 14
        let valueWidth = bodyWidth - keyWidth - gap
        let details = NSStackView()
        details.orientation = .vertical
        details.alignment = .leading
        details.spacing = 8
        details.detachesHiddenViews = true
        for (index, row) in rows.enumerated() {
            let line = NSStackView()
            line.orientation = .horizontal
            line.alignment = .firstBaseline
            line.spacing = gap
            let value = label(row.1, font: .systemFont(ofSize: 13), width: valueWidth)
            value.isSelectable = true
            value.identifier = NSUserInterfaceItemIdentifier(row.2)
            if row.2 == "about.windows" {
                value.toolTip = "Windows available to WindowHarbor. Windows on other Spaces may be unavailable."
            } else if row.2 == "about.spaces" {
                value.toolTip = "Read from macOS Spaces preferences; entries may overlap AX windows or be stale. Not a verified total window/display count."
            }
            line.addArrangedSubview(keys[index])
            line.addArrangedSubview(value)
            details.addArrangedSubview(line)
            NSLayoutConstraint.activate([
                keys[index].widthAnchor.constraint(equalToConstant: keyWidth),
                value.widthAnchor.constraint(equalToConstant: valueWidth),
                line.widthAnchor.constraint(equalTo: details.widthAnchor)
            ])
            if row.2 == "about.status", let savePositions {
                let saveRow = NSStackView()
                saveRow.orientation = .horizontal
                saveRow.identifier = NSUserInterfaceItemIdentifier("about.saveRow")
                saveRow.spacing = gap
                let indent = NSView()
                indent.widthAnchor.constraint(equalToConstant: keyWidth).isActive = true
                let save = NSButton(title: "Save Current Positions", target: target, action: savePositions)
                save.bezelStyle = .rounded
                save.identifier = NSUserInterfaceItemIdentifier("about.save")
                save.toolTip = "Accept the current readable window positions for this display setup."
                save.isEnabled = trusted && canSavePositions
                saveRow.addArrangedSubview(indent)
                saveRow.addArrangedSubview(save)
                saveRow.isHidden = !shouldOfferSave(status: status)
                details.addArrangedSubview(saveRow)
            }
        }
        addSection(details)
        addSection(separator())

        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.alignment = .centerY
        buttons.spacing = 10
        let profilesButton = NSButton(title: "Open Profiles Folder", target: target, action: openProfiles)
        let ok = NSButton(title: "OK", target: target, action: close)
        ok.keyEquivalent = "\r"
        for button in [profilesButton, ok] { button.bezelStyle = .rounded }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        [profilesButton, spacer, ok].forEach { buttons.addArrangedSubview($0) }
        addSection(buttons)

        // Width is known before fitting multiline text. Height follows the actual content.
        let size = NSSize(width: width, height: ceil(root.fittingSize.height) + 2 * margin)
        let content = NSView(frame: NSRect(origin: .zero, size: size))
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: margin),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -margin),
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: margin),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -margin)
        ])
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "About WindowHarbor"
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.contentView = content
        content.layoutSubtreeIfNeeded()
        return panel
    }
    /// Main-thread UI refresh only. Updates an already-open About panel without restarting it.
    static func update(_ panel: NSWindow, status: String, displayCount: Int, trusted: Bool,
                       windowCountDescription: String, spaceMetadataDescription: String = "Not yet read",
                       canSavePositions: Bool = true) {
        guard let content = panel.contentView, let root = content.subviews.first as? NSStackView else { return }
        let values = ["about.status": status, "about.displays": "\(displayCount)",
                      "about.windows": windowCountDescription, "about.spaces": spaceMetadataDescription,
                      "about.accessibility": trusted ? "Granted" : "Required"]
        var changed = false
        func updateFields(_ view: NSView) {
            if view.identifier?.rawValue == "about.saveRow" {
                let hidden = !shouldOfferSave(status: status)
                if view.isHidden != hidden { view.isHidden = hidden; changed = true }
            }
            if let button = view as? NSButton, button.identifier?.rawValue == "about.save" {
                let enabled = trusted && canSavePositions
                if button.isEnabled != enabled { button.isEnabled = enabled; changed = true }
            }
            if let field = view as? NSTextField, let id = field.identifier?.rawValue,
               let text = values[id], field.stringValue != text {
                field.stringValue = text
                changed = true
            }
            // Hidden arranged rows may be detached from subviews by NSStackView.
            let children = (view as? NSStackView)?.arrangedSubviews ?? view.subviews
            children.forEach(updateFields)
        }
        updateFields(root)
        guard changed else { return }
        let top = panel.frame.maxY
        panel.setContentSize(NSSize(width: 600, height: ceil(root.fittingSize.height) + 48))
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: top - panel.frame.height))
        content.layoutSubtreeIfNeeded()
    }

}
