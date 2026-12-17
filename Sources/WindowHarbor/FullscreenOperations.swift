import ApplicationServices
import Foundation
import HarborCore

/// Confined to Engine.queue. Each callback owns one operation, even when several windows
/// share a learning suspension. Cancellation removes ownership; completion is idempotent.
struct FullscreenOperations {
    struct Operation: Hashable {
        let id = UUID()
        let epoch: Int
        let generation: Int
    }

    enum Completion: Equatable {
        case ignored
        case pending
        case finished(generation: Int)
    }

    private var active: Set<Operation> = []
    private var latestGeneration: Int?
    var count: Int { active.count }

    mutating func begin(epoch: Int, generation: Int) -> Operation {
        let operation = Operation(epoch: epoch, generation: generation)
        active.insert(operation)
        latestGeneration = generation
        return operation
    }

    func contains(_ operation: Operation, currentEpoch: Int) -> Bool {
        operation.epoch == currentEpoch && active.contains(operation)
    }

    mutating func finish(_ operation: Operation, currentEpoch: Int) -> Completion {
        guard contains(operation, currentEpoch: currentEpoch) else { return .ignored }
        active.remove(operation)
        guard active.isEmpty, let generation = latestGeneration else { return .pending }
        latestGeneration = nil
        return .finished(generation: generation)
    }

    mutating func cancelAll() {
        active.removeAll()
        latestGeneration = nil
    }
}

/// AX boundary shared by fullscreen workflows and restore/learning observations.
/// Defaults use the same serial AX queue; tests supply inert handles and closures,
/// never the user's windows.
struct FullscreenAX {
    var focusedWindow: (pid_t?) -> AXUIElement? = { AX.focusedWindowOfFrontmostApp(preferredPID: $0) }
    var frame: (AXUIElement) -> Frame? = AX.frame
    var isFullscreen: (AXUIElement) -> Bool? = { AX.bool($0, "AXFullScreen") }
    var setFullscreen: (Bool, AXUIElement) -> Bool = { AX.setFullScreen($0, on: $1) }
    var setFrame: (Frame, AXUIElement) -> Bool = { AX.setFrame($0, on: $1) }
    var pressFullscreenButton: (AXUIElement) -> Bool = AX.pressFullScreenButton
    var isMinimized: (AXUIElement) -> Bool? = { AX.bool($0, kAXMinimizedAttribute) }
}
