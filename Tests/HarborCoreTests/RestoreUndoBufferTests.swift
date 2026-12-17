import Testing
import Foundation
@testable import HarborCore

struct RestoreUndoBufferTests {
    private func sampleWindow(_ name: String = "app.test", x: Double = 100) -> PreRestoreWindowFrame {
        PreRestoreWindowFrame(
            window: WindowIdentity(sessionID: UUID(), bundleID: name),
            frame: Frame(x: x, y: 120, width: 700, height: 500)
        )
    }

    private func samplePlacement(for item: PreRestoreWindowFrame, displayID: String = "A") -> Placement {
        Placement(
            window: item.window,
            displayID: displayID,
            normalizedFrame: Frame(x: 0.1, y: 0.1, width: 0.5, height: 0.5),
            mode: .floating,
            updatedAt: Date(timeIntervalSince1970: 500)
        )
    }

    @Test func testSingleStepConsumeAndRepeatUndoIsNoOp() {
        var buffer = RestoreUndoBuffer()
        #expect(!buffer.canUndo)
        let emptyConsume = buffer.consume()
        #expect(emptyConsume == nil)

        let win = sampleWindow()
        let recorded = buffer.record(
            environmentKey: "env-A",
            expectedEpoch: 3,
            currentEpoch: 3,
            windows: [win]
        )
        #expect(recorded)
        #expect(buffer.canUndo)

        let first = buffer.consume(forEnvironmentKey: "env-A", currentEpoch: 3)
        #expect(first == RestoreUndoSnapshot(
            environmentKey: "env-A",
            epoch: 3,
            windows: [win]
        ))
        #expect(!buffer.canUndo)

        // Repeated undo without a new restore returns nil and does not replay or mutate state a second time.
        let repeatSameEnv = buffer.consume(forEnvironmentKey: "env-A", currentEpoch: 3)
        let repeatAny = buffer.consume()
        #expect(repeatSameEnv == nil)
        #expect(repeatAny == nil)
    }

    @Test func testKeepsAtMostOnePreviousRestoreSnapshot() {
        var buffer = RestoreUndoBuffer()
        let firstWin = sampleWindow("first", x: 50)
        let secondWin = sampleWindow("second", x: 300)

        let recordedFirst = buffer.record(
            environmentKey: "env-A",
            expectedEpoch: 1,
            currentEpoch: 1,
            windows: [firstWin]
        )
        let recordedSecond = buffer.record(
            environmentKey: "env-A",
            expectedEpoch: 2,
            currentEpoch: 2,
            windows: [secondWin]
        )
        #expect(recordedFirst)
        #expect(recordedSecond)

        let consumed = buffer.consume(forEnvironmentKey: "env-A", currentEpoch: 2)
        let secondConsume = buffer.consume()
        #expect(consumed?.windows == [secondWin])
        #expect(secondConsume == nil)
    }

    @Test func testStaleEpochDuringRestoreRejectsRecordingAndInvalidatesBuffer() {
        var buffer = RestoreUndoBuffer()
        let firstWin = sampleWindow("first")
        let secondWin = sampleWindow("second")

        let recordedInitial = buffer.record(
            environmentKey: "env-A",
            expectedEpoch: 4,
            currentEpoch: 4,
            windows: [firstWin]
        )
        #expect(recordedInitial)
        #expect(buffer.canUndo)

        // A new epoch landed while another restore was running: must not overwrite with stale undo,
        // and the newer transition invalidates the old snapshot.
        let recordedStale = buffer.record(
            environmentKey: "env-A",
            expectedEpoch: 4,
            currentEpoch: 5,
            windows: [secondWin]
        )
        let afterStale = buffer.consume()
        #expect(!recordedStale)
        #expect(!buffer.canUndo)
        #expect(afterStale == nil)
    }

    @Test func testConsumeRejectsStaleEpochOrMismatchedEnvironment() {
        var buffer = RestoreUndoBuffer()
        let win = sampleWindow()
        let recorded = buffer.record(
            environmentKey: "env-A",
            expectedEpoch: 7,
            currentEpoch: 7,
            windows: [win]
        )
        #expect(recorded)

        // Different environment key does not consume env-A's snapshot while in the same epoch.
        let wrongEnv = buffer.consume(forEnvironmentKey: "env-B", currentEpoch: 7)
        #expect(wrongEnv == nil)
        #expect(buffer.canUndo)

        // Advancing epoch invalidates the stored snapshot on consume.
        let staleEpoch = buffer.consume(forEnvironmentKey: "env-A", currentEpoch: 8)
        #expect(staleEpoch == nil)
        #expect(!buffer.canUndo)
    }

    @Test func testEmptyRestoreDoesNotOverwriteExistingSnapshot() {
        var buffer = RestoreUndoBuffer()
        let win = sampleWindow()
        let recordedNonEmpty = buffer.record(
            environmentKey: "env-A",
            expectedEpoch: 2,
            currentEpoch: 2,
            windows: [win]
        )
        let recordedEmpty = buffer.record(
            environmentKey: "env-A",
            expectedEpoch: 2,
            currentEpoch: 2,
            windows: []
        )
        #expect(recordedNonEmpty)
        #expect(!recordedEmpty)
        #expect(buffer.latest?.windows == [win])
    }

    @Test func testUndoBufferDoesNotReadOrWriteProfileOrBackupFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ProfileStore(url: folder.appendingPathComponent("profiles.json"))
        let display = Display(
            id: "A",
            name: "A",
            frame: Frame(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: Frame(x: 0, y: 25, width: 1440, height: 850)
        )
        let environment = Environment(displays: [display])
        let win = sampleWindow()
        let savedPlacement = samplePlacement(for: win, displayID: "A")
        var db = ProfileDatabase()
        db.profiles[environment.key] = Profile(environment: environment, placements: [savedPlacement])

        // First save creates profiles.json; second save creates profiles.json.backup.
        try store.save(db)
        var secondDB = db
        secondDB.profiles[environment.key]?.placements[0].mode = .maximized
        try store.save(secondDB)

        let backupURL = store.url.appendingPathExtension("backup")
        let profileBytesBefore = try Data(contentsOf: store.url)
        let backupBytesBefore = try Data(contentsOf: backupURL)

        var buffer = RestoreUndoBuffer()
        let recorded = buffer.record(
            environmentKey: environment.key,
            expectedEpoch: 1,
            currentEpoch: 1,
            windows: [win]
        )
        #expect(recorded)
        let snapshot = buffer.consume(forEnvironmentKey: environment.key, currentEpoch: 1)
        let secondConsume = buffer.consume(forEnvironmentKey: environment.key, currentEpoch: 1)
        #expect(snapshot != nil)
        #expect(secondConsume == nil)

        #expect(try Data(contentsOf: store.url) == profileBytesBefore)
        #expect(try Data(contentsOf: backupURL) == backupBytesBefore)
    }
}
