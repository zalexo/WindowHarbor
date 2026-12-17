import AppKit
import Testing
@testable import WindowHarbor

@MainActor
struct AboutPanelTests {
    private let reportedStatus = "Unidentified windows skipped — saved positions preserved"

    private func fields(in view: NSView) -> [NSTextField] {
        (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap { fields(in: $0) }
    }

    @Test(arguments: ["Monitoring windows",
                      "Unidentified windows skipped — saved positions preserved",
                      String(repeating: "Unidentified windows skipped — saved positions preserved. ", count: 4)])
    func textStaysInsideThePanelWithoutClipping(status: String) throws {
        _ = NSApplication.shared
        let target = NSObject()
        let panel = AboutPanel.make(shortVersion: "0.1.0", buildNumber: "1", status: status,
                                    displayCount: 1, trusted: true, target: target,
                                    openProfiles: #selector(NSObject.description), close: #selector(NSObject.description))
        defer { panel.close() }
        let content = try #require(panel.contentView)
        content.layoutSubtreeIfNeeded()
        // NSTextField frames include a small optical inset outside their alignment rect.
        for field in fields(in: content) {
            let frame = field.convert(field.bounds, to: content)
            #expect(frame.minX >= 20)
            #expect(frame.maxX <= content.bounds.maxX - 20)
            #expect(frame.minY >= 20)
            #expect(frame.maxY <= content.bounds.maxY - 20)
            #expect(frame.height > 0)
        }
        let value = try #require(fields(in: content).first { $0.stringValue == status })
        #expect(value.lineBreakMode == .byWordWrapping)
        #expect(value.frame.height >= value.intrinsicContentSize.height - 0.5)
        if status.count > 200 { #expect(value.frame.height > 40) }
        let permission = try #require(fields(in: content).first { $0.stringValue == "Accessibility permission:" })
        #expect(permission.frame.width >= permission.intrinsicContentSize.width - 0.5)
    }

    @Test func panelOffersNoExternalWebsite() throws {
        _ = NSApplication.shared
        let target = NSObject()
        let panel = AboutPanel.make(shortVersion: "0.1.0", buildNumber: "1", status: "Monitoring",
                                    displayCount: 1, trusted: true, target: target,
                                    openProfiles: #selector(NSObject.description), close: #selector(NSObject.description))
        defer { panel.close() }
        let content = try #require(panel.contentView)
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views($0) } }
        let texts = views(content).compactMap { view -> String? in
            (view as? NSButton)?.title ?? (view as? NSTextField)?.stringValue
        }
        #expect(texts.contains("Open Profiles Folder"))
        #expect(!texts.contains { $0.localizedCaseInsensitiveContains("website") || $0.contains("http") })
    }

    @Test func longStatusIncreasesHeightInsteadOfChangingWidth() throws {
        _ = NSApplication.shared
        let target = NSObject()
        func make(_ status: String) -> NSPanel {
            AboutPanel.make(shortVersion: "0.1.0", buildNumber: "1", status: status,
                            displayCount: 1, trusted: false, target: target,
                            openProfiles: #selector(NSObject.description), close: #selector(NSObject.description))
        }
        let short = make("Monitoring windows")
        let long = make(String(repeating: reportedStatus + ". ", count: 4))
        defer { short.close(); long.close() }
        #expect(short.contentView?.bounds.width == long.contentView?.bounds.width)
        #expect(try #require(long.contentView).bounds.height > #require(short.contentView).bounds.height)
    }
    @Test func matchingNoticeOffersExplicitSaveAndTracksPermissionAndRecovery() throws {
        _ = NSApplication.shared
        let target = SaveActionTarget()
        let panel = AboutPanel.make(shortVersion: "0.1.0", buildNumber: "1", status: "Monitoring",
                                    displayCount: 1, trusted: true, target: target,
                                    openProfiles: #selector(NSObject.description), close: #selector(NSObject.description),
                                    savePositions: #selector(SaveActionTarget.save))
        defer { panel.close() }
        let content = try #require(panel.contentView)
        func find(_ view: NSView, _ id: String) -> NSView? {
            if view.identifier?.rawValue == id { return view }
            return view.subviews.lazy.compactMap { find($0, id) }.first
        }
        let row = try #require(find(content, "about.saveRow"))
        let button = try #require(find(content, "about.save") as? NSButton)
        #expect(row.isHidden)
        let normalHeight = content.bounds.height
        let warning = "Could not match 3 windows to saved layouts — positions preserved"
        func update(_ status: String = warning, trusted: Bool = true, canSave: Bool = true) {
            AboutPanel.update(panel, status: status, displayCount: 1, trusted: trusted,
                              windowCountDescription: "10", canSavePositions: canSave)
        }
        update()
        #expect(!row.isHidden && button.isEnabled)
        #expect(content.bounds.height > normalHeight)
        let frame = button.convert(button.bounds, to: content)
        #expect(frame.minX >= 20 && frame.maxX <= content.bounds.width - 20)
        #expect(frame.minY >= 20 && frame.maxY <= content.bounds.height - 20)
        #expect(target.saveCalls == 0) // Merely displaying the notice never invokes Save.
        button.performClick(nil)
        #expect(target.saveCalls == 1)
        update(canSave: false) // Recovery in progress, without any status-text change.
        #expect(!button.isEnabled)
        button.performClick(nil)
        #expect(target.saveCalls == 1)
        update(trusted: false)
        #expect(!button.isEnabled)
        update("Monitoring")
        #expect(row.isHidden)
        #expect(content.bounds.height < normalHeight + 10)
        update() // A later notice must reappear in the same open About panel.
        #expect(!row.isHidden && button.isEnabled)
        #expect(target.saveCalls == 1)
    }

    @Test func liveRefreshKeepsTheCountVisibleAlongsideAMatchingWarning() throws {
        _ = NSApplication.shared
        let target = NSObject()
        let panel = AboutPanel.make(shortVersion: "0.1.0", buildNumber: "1", status: "Starting…",
                                    displayCount: 1, trusted: true, target: target,
                                    openProfiles: #selector(NSObject.description), close: #selector(NSObject.description))
        defer { panel.close() }
        let content = try #require(panel.contentView)
        func value(_ id: String) throws -> NSTextField {
            try #require(fields(in: content).first { $0.identifier?.rawValue == id })
        }
        #expect(try value("about.windows").stringValue == "Waiting for first scan")
        let warning = "Could not match 3 windows to saved layouts — positions preserved"
        AboutPanel.update(panel, status: String(repeating: warning + ". ", count: 3),
                          displayCount: 2, trusted: true, windowCountDescription: "12",
                          spaceMetadataDescription: "7 fullscreen entries · 6 display entries")
        #expect(try value("about.windows").stringValue == "12")
        #expect(try value("about.spaces").stringValue == "7 fullscreen entries · 6 display entries")
        #expect(try value("about.status").stringValue.contains("Could not match 3"))
        for field in fields(in: content) {
            let frame = field.convert(field.bounds, to: content)
            #expect(frame.minX >= 20 && frame.maxX <= content.bounds.width - 20)
            #expect(frame.minY >= 20 && frame.maxY <= content.bounds.height - 20)
        }
        AboutPanel.update(panel, status: "Accessibility permission required", displayCount: 2,
                          trusted: false, windowCountDescription: "Unavailable (Accessibility required)")
        #expect(try value("about.windows").stringValue == "Unavailable (Accessibility required)")
        #expect(try value("about.accessibility").stringValue == "Required")
    }

}

@MainActor
private final class SaveActionTarget: NSObject {
    var saveCalls = 0
    @objc func save() { saveCalls += 1 }
}
