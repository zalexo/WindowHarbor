import Foundation

public enum WindowSpaceVisibility: Equatable, Sendable {
    case onActiveSpace
    case offActiveSpace(sinceSpaceEpoch: Int)
}

public struct TrackedWindowState: Equatable, Sendable {
    public var sessionID: UUID
    public var bundleID: String
    public var lastDisplayID: String
    public var lastWindowedDisplayID: String?
    public var lastWindowedFrame: Frame?
    public var lastFullscreenDisplayID: String?
    public var visibility: WindowSpaceVisibility
    public var isFullscreen: Bool?
    public var isMinimized: Bool
    /// The Space of the last reading that named one. An unknown reading never clears it.
    public var lastSpace: WindowSpacePlace?

    public init(
        sessionID: UUID,
        bundleID: String,
        lastDisplayID: String,
        lastWindowedDisplayID: String? = nil,
        lastWindowedFrame: Frame? = nil,
        lastFullscreenDisplayID: String? = nil,
        visibility: WindowSpaceVisibility = .onActiveSpace,
        isFullscreen: Bool? = nil,
        isMinimized: Bool = false,
        lastSpace: WindowSpacePlace? = nil
    ) {
        self.sessionID = sessionID
        self.bundleID = bundleID
        self.lastDisplayID = lastDisplayID
        self.lastWindowedDisplayID = lastWindowedDisplayID
        self.lastWindowedFrame = lastWindowedFrame
        self.lastFullscreenDisplayID = lastFullscreenDisplayID
        self.visibility = visibility
        self.isFullscreen = isFullscreen
        self.isMinimized = isMinimized
        self.lastSpace = lastSpace
    }
}

public struct TrackedWindowObservation: Equatable, Sendable {
    public var window: WindowIdentity
    public var displayID: String?
    public var frame: Frame?
    public var minimized: Bool?
    public var axFullScreen: Bool?
    /// What the Space read says about this window. `unknown` means "behave as before".
    public var spaceVisibility: SpaceVisibility
    public var space: WindowSpacePlace?
    /// Input of `SpaceRestorePolicy`; nil unless the read was stable and answered for this window.
    public var restoreFacts: SpaceRestoreFacts?
    /// Stored with the frame by the same admitted learning write; nil when unknown.
    public var spaceEvidence: SpaceEvidence?

    public init(
        window: WindowIdentity,
        displayID: String?,
        frame: Frame?,
        minimized: Bool?,
        axFullScreen: Bool?,
        spaceVisibility: SpaceVisibility = .unknown,
        space: WindowSpacePlace? = nil,
        restoreFacts: SpaceRestoreFacts? = nil,
        spaceEvidence: SpaceEvidence? = nil
    ) {
        self.window = window
        self.displayID = displayID
        self.frame = frame
        self.minimized = minimized
        self.axFullScreen = axFullScreen
        self.spaceVisibility = spaceVisibility
        self.space = space
        self.restoreFacts = restoreFacts
        self.spaceEvidence = spaceEvidence
    }
}

public enum WindowSpaceTransition: Equatable, Sendable {
    case appeared(bundleID: String, sessionID: UUID, displayID: String, isFullscreen: Bool, spaceEpoch: Int)
    case enteredFullscreen(bundleID: String, sessionID: UUID, fromDisplayID: String?, toDisplayID: String, spaceEpoch: Int)
    case exitedFullscreen(bundleID: String, sessionID: UUID, fromDisplayID: String?, toDisplayID: String, spaceEpoch: Int)
    case movedDisplay(bundleID: String, sessionID: UUID, fromDisplayID: String, toDisplayID: String, isFullscreen: Bool, spaceEpoch: Int)
    case leftActiveSpace(bundleID: String, sessionID: UUID, lastDisplayID: String, wasFullscreen: Bool, spaceEpoch: Int)
    case returnedToActiveSpace(bundleID: String, sessionID: UUID, displayID: String, isFullscreen: Bool, spaceEpoch: Int)
    case closed(bundleID: String, sessionID: UUID, lastDisplayID: String, spaceEpoch: Int)
    /// The Space read names another Space than the one before. Only from a known reading.
    case movedSpace(bundleID: String, sessionID: UUID, fromSpace: String, toSpace: String, spaceShown: Bool, spaceEpoch: Int)
}

/// Pure per-window state machine tracking transitions across displays, fullscreen, and active Spaces.
public struct WindowSpaceTracker: Equatable, Sendable {
    public private(set) var windows: [UUID: TrackedWindowState] = [:]
    private var order: [UUID] = []

    public init() {}

    public func state(for sessionID: UUID) -> TrackedWindowState? {
        windows[sessionID]
    }

    @discardableResult
    public mutating func observe(
        scan: [TrackedWindowObservation],
        aliveSessionIDs: Set<UUID>,
        spaceEpoch: Int
    ) -> [WindowSpaceTransition] {
        var transitions: [WindowSpaceTransition] = []
        var seenInScan: Set<UUID> = []

        for obs in scan {
            let sessionID = obs.window.sessionID
            seenInScan.insert(sessionID)

            if obs.minimized == true {
                if var existing = windows[sessionID] {
                    existing.isMinimized = true
                    if let displayID = obs.displayID, !displayID.isEmpty {
                        existing.lastDisplayID = displayID
                    }
                    windows[sessionID] = existing
                }
                continue
            }

            // A reading that says the window's desktop is not shown replaces the guess from absence.
            // Its frame and fullscreen flag may be stale, so they change nothing here.
            if obs.spaceVisibility == .hidden, var prev = windows[sessionID] {
                if prev.visibility == .onActiveSpace && !prev.isMinimized {
                    prev.visibility = .offActiveSpace(sinceSpaceEpoch: spaceEpoch)
                    transitions.append(.leftActiveSpace(
                        bundleID: obs.window.bundleID,
                        sessionID: sessionID,
                        lastDisplayID: prev.lastDisplayID,
                        wasFullscreen: prev.isFullscreen == true,
                        spaceEpoch: spaceEpoch
                    ))
                }
                noteSpace(of: obs, in: &prev, into: &transitions, spaceEpoch: spaceEpoch)
                windows[sessionID] = prev
                continue
            }

            guard let displayID = obs.displayID, !displayID.isEmpty else {
                continue
            }

            if var prev = windows[sessionID] {
                let effectiveFullscreen = obs.axFullScreen ?? prev.isFullscreen ?? false

                if obs.axFullScreen == true && prev.isFullscreen != true {
                    let fromDisplay = prev.lastWindowedDisplayID ?? prev.lastDisplayID
                    transitions.append(.enteredFullscreen(
                        bundleID: obs.window.bundleID,
                        sessionID: sessionID,
                        fromDisplayID: fromDisplay,
                        toDisplayID: displayID,
                        spaceEpoch: spaceEpoch
                    ))
                } else if obs.axFullScreen == false && prev.isFullscreen == true {
                    let fromDisplay = prev.lastFullscreenDisplayID ?? prev.lastDisplayID
                    transitions.append(.exitedFullscreen(
                        bundleID: obs.window.bundleID,
                        sessionID: sessionID,
                        fromDisplayID: fromDisplay,
                        toDisplayID: displayID,
                        spaceEpoch: spaceEpoch
                    ))
                } else {
                    if case .offActiveSpace = prev.visibility {
                        transitions.append(.returnedToActiveSpace(
                            bundleID: obs.window.bundleID,
                            sessionID: sessionID,
                            displayID: displayID,
                            isFullscreen: effectiveFullscreen,
                            spaceEpoch: spaceEpoch
                        ))
                    }
                    if displayID != prev.lastDisplayID {
                        transitions.append(.movedDisplay(
                            bundleID: obs.window.bundleID,
                            sessionID: sessionID,
                            fromDisplayID: prev.lastDisplayID,
                            toDisplayID: displayID,
                            isFullscreen: effectiveFullscreen,
                            spaceEpoch: spaceEpoch
                        ))
                    }
                }

                prev.bundleID = obs.window.bundleID
                prev.lastDisplayID = displayID
                prev.visibility = .onActiveSpace
                prev.isMinimized = false
                if let axFullScreen = obs.axFullScreen {
                    prev.isFullscreen = axFullScreen
                    if axFullScreen {
                        prev.lastFullscreenDisplayID = displayID
                    } else {
                        prev.lastWindowedDisplayID = displayID
                        if let frame = obs.frame {
                            prev.lastWindowedFrame = frame
                        }
                    }
                }
                noteSpace(of: obs, in: &prev, into: &transitions, spaceEpoch: spaceEpoch)
                windows[sessionID] = prev
            } else {
                let isFullscreen = obs.axFullScreen == true
                let state = TrackedWindowState(
                    sessionID: sessionID,
                    bundleID: obs.window.bundleID,
                    lastDisplayID: displayID,
                    lastWindowedDisplayID: obs.axFullScreen == false ? displayID : nil,
                    lastWindowedFrame: obs.axFullScreen == false ? obs.frame : nil,
                    lastFullscreenDisplayID: obs.axFullScreen == true ? displayID : nil,
                    visibility: obs.spaceVisibility == .hidden ? .offActiveSpace(sinceSpaceEpoch: spaceEpoch) : .onActiveSpace,
                    isFullscreen: obs.axFullScreen,
                    isMinimized: false,
                    lastSpace: obs.space
                )
                windows[sessionID] = state
                order.append(sessionID)
                transitions.append(.appeared(
                    bundleID: obs.window.bundleID,
                    sessionID: sessionID,
                    displayID: displayID,
                    isFullscreen: isFullscreen,
                    spaceEpoch: spaceEpoch
                ))
            }
        }

        var remainingOrder: [UUID] = []
        remainingOrder.reserveCapacity(order.count)

        for sessionID in order {
            guard var state = windows[sessionID] else { continue }
            if seenInScan.contains(sessionID) {
                remainingOrder.append(sessionID)
                continue
            }

            if !aliveSessionIDs.contains(sessionID) {
                windows.removeValue(forKey: sessionID)
                transitions.append(.closed(
                    bundleID: state.bundleID,
                    sessionID: sessionID,
                    lastDisplayID: state.lastDisplayID,
                    spaceEpoch: spaceEpoch
                ))
            } else {
                if state.visibility == .onActiveSpace && !state.isMinimized {
                    state.visibility = .offActiveSpace(sinceSpaceEpoch: spaceEpoch)
                    windows[sessionID] = state
                    transitions.append(.leftActiveSpace(
                        bundleID: state.bundleID,
                        sessionID: sessionID,
                        lastDisplayID: state.lastDisplayID,
                        wasFullscreen: state.isFullscreen == true,
                        spaceEpoch: spaceEpoch
                    ))
                }
                remainingOrder.append(sessionID)
            }
        }

        order = remainingOrder
        return transitions
    }

    /// Reports `movedSpace` when a known reading names another Space than the last known one.
    private func noteSpace(of obs: TrackedWindowObservation, in state: inout TrackedWindowState,
                           into transitions: inout [WindowSpaceTransition], spaceEpoch: Int) {
        guard let space = obs.space else { return }
        if let last = state.lastSpace, last.id != space.id {
            transitions.append(.movedSpace(
                bundleID: obs.window.bundleID,
                sessionID: obs.window.sessionID,
                fromSpace: last.token,
                toSpace: space.token,
                spaceShown: obs.spaceVisibility == .shown,
                spaceEpoch: spaceEpoch
            ))
        }
        state.lastSpace = space
    }
}
