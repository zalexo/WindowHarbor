import AppKit
import HarborCore

/// Main-thread presentation only. Shows the summaries Engine already published;
/// building or refreshing this panel starts no Engine work, AX call or file IO.
enum SavedSetupsPanel {
    static let width: CGFloat = 660
    private static let margin: CGFloat = 24
    private static let columnSpacing: CGFloat = 14
    private static let markerWidth: CGFloat = 16
    private static let countWidth: CGFloat = 100
    private static let dateWidth: CGFloat = 150

    static func make(setups: [SavedSetupSummary], currentKey: String?, target: AnyObject,
                     close: Selector) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 200),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "Saved Setups"
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        install(in: panel, setups: setups, currentKey: currentKey, target: target, close: close)
        return panel
    }

    /// Rebuilds the content of an already-open panel, keeping its top-left corner in place.
    static func update(_ panel: NSWindow, setups: [SavedSetupSummary], currentKey: String?,
                       target: AnyObject, close: Selector) {
        let top = panel.frame.maxY
        install(in: panel, setups: setups, currentKey: currentKey, target: target, close: close)
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: top - panel.frame.height))
    }

    /// One line above the table: whether the connected displays already have a saved layout.
    static func headline(setups: [SavedSetupSummary], currentKey: String?) -> String {
        let total = setups.count == 1 ? "1 saved display setup" : "\(setups.count) saved display setups"
        guard let currentKey else { return total }
        guard let current = setups.first(where: { $0.environmentKey == currentKey }) else {
            return "\(total) · the connected displays are not saved yet"
        }
        let windows = current.savedWindows == 1 ? "1 window" : "\(current.savedWindows) windows"
        return "\(total) · the connected displays are saved with \(windows)"
    }

    private static func install(in panel: NSWindow, setups: [SavedSetupSummary], currentKey: String?,
                                target: AnyObject, close: Selector) {
        let bodyWidth = width - 2 * margin
        let titleWidth = bodyWidth - markerWidth - countWidth - dateWidth - 3 * columnSpacing
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.translatesAutoresizingMaskIntoConstraints = false
        root.widthAnchor.constraint(equalToConstant: bodyWidth).isActive = true

        func text(_ string: String, width: CGFloat, weight: NSFont.Weight = .regular,
                  color: NSColor = .labelColor, alignment: NSTextAlignment = .left,
                  identifier: String? = nil) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: string)
            field.font = .systemFont(ofSize: 13, weight: weight)
            field.textColor = color
            field.alignment = alignment
            field.maximumNumberOfLines = 0
            field.preferredMaxLayoutWidth = width
            field.isSelectable = false
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.setContentCompressionResistancePriority(.required, for: .vertical)
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
            if let identifier { field.identifier = NSUserInterfaceItemIdentifier(identifier) }
            return field
        }
        func addSection(_ view: NSView) {
            root.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }

        addSection(text(headline(setups: setups, currentKey: currentKey), width: bodyWidth,
                        weight: .semibold, identifier: "setups.headline"))

        if setups.isEmpty {
            addSection(text("No saved setups yet.", width: bodyWidth, color: .secondaryLabelColor,
                            identifier: "setups.empty"))
        } else {
            // Interface text is English regardless of the system language.
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "d MMM yyyy, HH:mm"
            let grid = NSGridView(numberOfColumns: 4, rows: 0)
            grid.rowSpacing = 8
            grid.columnSpacing = columnSpacing
            grid.rowAlignment = .firstBaseline
            grid.identifier = NSUserInterfaceItemIdentifier("setups.table")
            grid.addRow(with: [
                text("", width: markerWidth),
                text("Displays", width: titleWidth, weight: .medium, color: .secondaryLabelColor),
                text("Saved windows", width: countWidth, weight: .medium, color: .secondaryLabelColor,
                     alignment: .right),
                text("Last change", width: dateWidth, weight: .medium, color: .secondaryLabelColor)
            ])
            for (index, setup) in setups.enumerated() {
                let isCurrent = setup.environmentKey == currentKey
                let color: NSColor = setup.savedWindows == 0 ? .secondaryLabelColor : .labelColor
                let marker = text(isCurrent ? "✓" : "", width: markerWidth, weight: .semibold,
                                  identifier: "setups.current.\(index)")
                marker.setAccessibilityLabel(isCurrent ? "Connected now" : "")
                marker.toolTip = isCurrent ? "These displays are connected now." : nil
                grid.addRow(with: [
                    marker,
                    text(setup.title, width: titleWidth, weight: isCurrent ? .semibold : .regular,
                         color: color, identifier: "setups.title.\(index)"),
                    text("\(setup.savedWindows)", width: countWidth, color: color, alignment: .right,
                         identifier: "setups.windows.\(index)"),
                    text(setup.lastChange.map(formatter.string(from:)) ?? "—", width: dateWidth,
                         color: color, identifier: "setups.changed.\(index)")
                ])
            }
            addSection(grid)
        }

        let line = NSBox()
        line.boxType = .separator
        addSection(line)
        addSection(text("A setup is one exact combination and arrangement of displays; ✓ marks the one "
                        + "connected now. Counts for the other setups are updated the next time they are "
                        + "connected. Window titles are never stored.",
                        width: bodyWidth, color: .secondaryLabelColor, identifier: "setups.note"))

        let buttons = NSStackView()
        buttons.orientation = .horizontal
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let ok = NSButton(title: "OK", target: target, action: close)
        ok.bezelStyle = .rounded
        ok.keyEquivalent = "\r"
        buttons.addArrangedSubview(spacer)
        buttons.addArrangedSubview(ok)
        addSection(buttons)

        let size = NSSize(width: width, height: ceil(root.fittingSize.height) + 2 * margin)
        let content = NSView(frame: NSRect(origin: .zero, size: size))
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: margin),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -margin),
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: margin),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -margin)
        ])
        panel.contentView = content
        panel.setContentSize(size)
        content.layoutSubtreeIfNeeded()
    }
}
