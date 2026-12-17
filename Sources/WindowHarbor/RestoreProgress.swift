import Foundation
import HarborCore

/// One restore pass, confined to Engine.queue. Request acceptance is not verification.
final class RestoreProgress {
    enum Phase { case scheduled, applied, verified, failed }
    let epoch: Int
    var attempted = 0
    var geometryApplied = 0
    var geometryFailed = 0
    var skipped = 0
    /// Windows left alone because their desktop is not shown and belongs to another display.
    var deferred = 0
    private(set) var fullscreen: [UUID: Phase] = [:]

    init(epoch: Int) { self.epoch = epoch }
    func schedule(_ id: UUID) { fullscreen[id] = .scheduled }
    func applied(_ id: UUID) {
        guard fullscreen[id] == .scheduled else { return }
        fullscreen[id] = .applied
    }
    func finish(_ id: UUID, verified: Bool) {
        guard fullscreen[id] == .scheduled || fullscreen[id] == .applied else { return }
        fullscreen[id] = verified ? .verified : .failed
    }
    var pending: Int { fullscreen.values.filter { $0 == .scheduled || $0 == .applied }.count }
    var verified: Int { fullscreen.values.filter { $0 == .verified }.count }
    var failed: Int { geometryFailed + fullscreen.values.filter { $0 == .failed }.count }
    var applied: Int { geometryApplied + fullscreen.values.filter { $0 == .applied || $0 == .verified }.count }
    var message: String {
        var text = "Applied geometry \(geometryApplied) · fullscreen verified \(verified) · pending \(pending) · skipped \(skipped) · failed \(failed)"
        if let waiting = SpaceRestoreText.waitingLine(deferred: deferred) { text += " · \(waiting)" }
        return text
    }
}
