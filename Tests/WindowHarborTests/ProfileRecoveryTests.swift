import Foundation
import HarborCore
import Testing
@testable import WindowHarbor

private final class RecoveryTrace {
    var messages: [String] = []
    var onCapture: (() -> Void)?
    func record(_ event: TraceEvent) {
        messages.append(event.message)
        if event.message.contains("outcome=") { onCapture?() }
    }
}

@MainActor
private final class RecoveryFixture {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let registry = FullscreenStubRegistry()
    let trace = RecoveryTrace()
    let status = FullscreenStatusProbe()
    let broken = Data("original broken database".utf8)
    let display = Display(id: "recovered-display", name: "Synthetic",
                          frame: Frame(x: 0, y: 0, width: 1000, height: 800),
                          visibleFrame: Frame(x: 0, y: 0, width: 1000, height: 800))
    let backup: Data
    var engine: Engine!
    var availability: [Bool] = []
    var store: ProfileStore { ProfileStore(url: folder.appendingPathComponent("profiles.json")) }
    var backupURL: URL { store.url.appendingPathExtension("backup") }
    var env: Environment { Environment(displays: [display]) }

    init(healthy: Bool = false, missingMain: Bool = false) throws {
        let environment = Environment(displays: [display])
        var db = ProfileDatabase()
        db.profiles[environment.key] = Profile(environment: environment, placements: [Placement(
            window: WindowIdentity(sessionID: UUID(), bundleID: "example.recovery"), displayID: display.id,
            normalizedFrame: Frame(x: 0.1, y: 0.1, width: 0.5, height: 0.5), mode: .floating)])
        backup = try JSONEncoder().encode(db)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try backup.write(to: folder.appendingPathComponent("profiles.json.backup"))
        if !missingMain { try (healthy ? backup : broken).write(to: folder.appendingPathComponent("profiles.json")) }
    }

    func start() async -> Bool {
        await withCheckedContinuation { continuation in
            let trace = self.trace
            engine = Engine(profileURL: store.url, registry: registry, accessibilityTrusted: { true },
                            trace: trace.record, now: { Date(timeIntervalSince1970: 100) },
                            scheduleWork: EngineDelays().schedule)
            engine.onStatus = status.receive
            var pending: CheckedContinuation<Bool, Never>? = continuation
            engine.onRecoveryAvailabilityChanged = { [weak self] available in
                self?.availability.append(available)
                let waiting = pending
                pending = nil
                waiting?.resume(returning: available)
            }
        }
    }

    func recover(topologyChange: Bool = false) async -> Result<Void, Error> {
        await withCheckedContinuation { continuation in
            if topologyChange {
                let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
                ProfileWork.queue.async { held.signal(); release.wait() }
                #expect(held.wait(timeout: .now() + 2) == .success)
                engine.recoverProfileFromBackup { continuation.resume(returning: $0) }
                engine.queue.sync {}
                engine.freeze(topologyBreak: true)
                engine.queue.sync {}
                release.signal() // Never yield main while the shared file queue is held.
            } else {
                engine.recoverProfileFromBackup {
                    #expect(Thread.isMainThread)
                    continuation.resume(returning: $0)
                }
            }
        }
    }

    func assertPausedWithoutWrites() throws {
        let original = try Data(contentsOf: store.url), preservedBackup = try Data(contentsOf: backupURL)
        let captured = DispatchSemaphore(value: 0)
        engine.queue.sync { trace.onCapture = { captured.signal() } }
        engine.requestCapture(manual: false, delay: 0)
        #expect(captured.wait(timeout: .now() + 2) == .success)
        engine.queue.sync {
            trace.onCapture = nil
            #expect(trace.messages.last { $0.contains("outcome=") }?.contains("reason=paused") == true)
            #expect(registry.scans == 0)
        }
        ProfileWork.queue.sync {}
        engine.queue.sync {}
        #expect(try Data(contentsOf: store.url) == original)
        #expect(try Data(contentsOf: backupURL) == preservedBackup)
    }

    func close() {
        engine.setPaused(true)
        engine.queue.sync { trace.onCapture = nil }
        ProfileWork.queue.sync {}
        engine.queue.sync {}
        try? FileManager.default.removeItem(at: folder)
    }
}

@MainActor
struct ProfileRecoveryTests {
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func recoveryInstallsValidatedProfileAndStaysPausedWithoutAX(topologyChange: Bool) async throws {
        let f = try RecoveryFixture()
        defer { f.close() }
        #expect(await f.start())
        try await f.recover(topologyChange: topologyChange).get()
        #expect(try Data(contentsOf: f.store.url) == f.backup)
        #expect(try Data(contentsOf: f.backupURL) == f.backup)
        #expect(try Data(contentsOf: f.store.url.appendingPathExtension("corrupt")) == f.broken)
        #expect(f.availability.last == false)
        let observation = f.engine.observationTrace(displayUUIDs: [f.display.id], environmentKey: f.env.key, spaceEpoch: 0)
        #expect(observation.placementDisplayIDs == [f.display.id])
        try f.assertPausedWithoutWrites()
    }

    @Test(.timeLimit(.minutes(1)))
    func invalidBackupKeepsReadFailureAndCanBeRetried() async throws {
        let f = try RecoveryFixture()
        defer { f.close() }
        let invalid = Data("invalid backup".utf8)
        try invalid.write(to: f.backupURL)
        #expect(await f.start())
        if case .success = await f.recover() { Issue.record("Invalid backup must fail") }
        #expect(f.availability.last == true)
        #expect(try Data(contentsOf: f.store.url) == f.broken)
        #expect(try Data(contentsOf: f.backupURL) == invalid)
        #expect(!FileManager.default.fileExists(atPath: f.store.url.appendingPathExtension("corrupt").path))
        #expect(f.engine.queue.sync { f.registry.scans } == 0)
        try f.backup.write(to: f.backupURL)
        try await f.recover().get()
        #expect(f.availability.last == false)
        try f.assertPausedWithoutWrites()
    }

    @Test(.timeLimit(.minutes(1)))
    func survivingBackupMakesMissingMainRecoverableInsteadOfLearningEmptyDatabase() async throws {
        let f = try RecoveryFixture(missingMain: true)
        defer { f.close() }
        #expect(await f.start())
        try await f.recover().get()
        #expect(try Data(contentsOf: f.store.url) == f.backup)
        try f.assertPausedWithoutWrites()
    }

    @Test(.timeLimit(.minutes(1)))
    func healthyDatabaseRejectsRecoveryAndDoesNotCreateCopies() async throws {
        let f = try RecoveryFixture(healthy: true)
        defer { f.close() }
        #expect(await f.start() == false)
        let files = try FileManager.default.contentsOfDirectory(atPath: f.folder.path).sorted()
        if case .failure(let error) = await f.recover() {
            #expect(error is ProfileRecoveryError)
        } else { Issue.record("Healthy profile must not be replaced") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.folder.path).sorted() == files)
        #expect(try Data(contentsOf: f.store.url) == f.backup)
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentRecoveryRequestsPerformOnlyOneReplacement() async throws {
        let f = try RecoveryFixture()
        defer { f.close() }
        #expect(await f.start())
        let results: [Result<Void, Error>] = await withCheckedContinuation { continuation in
            let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            ProfileWork.queue.async { held.signal(); release.wait() }
            #expect(held.wait(timeout: .now() + 2) == .success)
            var results: [Result<Void, Error>] = []
            let complete: (Result<Void, Error>) -> Void = {
                results.append($0)
                if results.count == 2 { continuation.resume(returning: results) }
            }
            f.engine.recoverProfileFromBackup(completion: complete)
            f.engine.recoverProfileFromBackup(completion: complete)
            f.engine.queue.sync {}
            release.signal()
        }
        #expect(results.filter { if case .success = $0 { return true }; return false }.count == 1)
        #expect(results.contains { if case .failure(ProfileRecoveryError.alreadyRunning) = $0 { return true }; return false })
        let files = try FileManager.default.contentsOfDirectory(atPath: f.folder.path)
        #expect(files.filter { $0.hasSuffix("corrupt") }.count == 1)
        try f.assertPausedWithoutWrites()
    }
}
