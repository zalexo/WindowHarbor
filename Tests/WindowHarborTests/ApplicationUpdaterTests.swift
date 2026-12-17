import Foundation
import Testing
@testable import WindowHarbor

@MainActor
private final class FakeUpdateDriver: ManualUpdateDriver {
    var canCheckForUpdates = true
    var onAvailabilityChanged: (() -> Void)?
    var startCount = 0
    var checkCount = 0
    var startError: Error?

    func start() throws {
        startCount += 1
        if let startError { throw startError }
    }

    func checkForUpdates() {
        checkCount += 1
        canCheckForUpdates = false
        onAvailabilityChanged?()
    }

    func finish() {
        canCheckForUpdates = true
        onAvailabilityChanged?()
    }
}

@Suite @MainActor
struct ApplicationUpdaterTests {
    @Test func constructionAndMenuAvailabilityNeverCreateOrStartADriver() {
        var factoryCalls = 0
        let updater = ApplicationUpdater { factoryCalls += 1; return FakeUpdateDriver() }
        for _ in 0..<10 { #expect(updater.canCheckForUpdates) }
        #expect(factoryCalls == 0)
    }

    @Test func busyClicksAreIgnoredAndOneDriverSurvivesSeveralChecks() {
        let driver = FakeUpdateDriver()
        var factoryCalls = 0
        let updater = ApplicationUpdater { factoryCalls += 1; return driver }
        updater.checkForUpdates()
        updater.checkForUpdates()
        #expect(!updater.canCheckForUpdates)
        #expect(driver.checkCount == 1)
        driver.finish()
        #expect(updater.canCheckForUpdates)
        updater.checkForUpdates()
        #expect(driver.checkCount == 2)
        #expect(driver.startCount == 1)
        #expect(factoryCalls == 1)
    }

    @Test func failedStartupReportsErrorWithoutCheckingAndCanBeRetried() {
        let failed = FakeUpdateDriver()
        failed.startError = NSError(domain: "fixture", code: 1)
        let successful = FakeUpdateDriver()
        var factoryCalls = 0
        var errorCount = 0
        let updater = ApplicationUpdater {
            factoryCalls += 1
            return factoryCalls == 1 ? failed : successful
        }
        updater.onError = { _ in errorCount += 1 }
        updater.checkForUpdates()
        #expect(errorCount == 1)
        #expect(failed.checkCount == 0)
        #expect(updater.canCheckForUpdates)
        updater.checkForUpdates()
        #expect(successful.checkCount == 1)
        #expect(errorCount == 1)
    }

    @Test func availabilityChangesReachTheMenuWithoutAnotherCheck() {
        let driver = FakeUpdateDriver()
        let updater = ApplicationUpdater { driver }
        var states: [Bool] = []
        updater.onAvailabilityChanged = { [weak updater] in
            if let updater { states.append(updater.canCheckForUpdates) }
        }
        updater.checkForUpdates()
        let checks = driver.checkCount
        driver.finish()
        #expect(states.first == false)
        #expect(states.last == true)
        #expect(driver.checkCount == checks)
    }

    @Test func checkGateRejectsBackgroundAndConsumesExactlyOneUserRequest() throws {
        let policy = ManualUpdatePolicy()
        #expect(throws: NSError.self) { try policy.admitCheck(userInitiated: true) }
        policy.requestUserCheck()
        #expect(throws: NSError.self) { try policy.admitCheck(userInitiated: false) }
        try policy.admitCheck(userInitiated: true)
        #expect(throws: NSError.self) { try policy.admitCheck(userInitiated: true) }
    }

    @Test func installationRequiresADirectHTTPSArchiveRatherThanAnInsecureOrMissingURL() throws {
        let policy = ManualUpdatePolicy()
        try policy.admitInstallation(archiveURL: URL(string: "https://github.com/zalexo/WindowHarbor/releases/download/v0.2.0-beta.1/WindowHarbor-0.2.0-beta.1-arm64.zip"))
        for candidate in [nil, "http://example.com/app.zip", "file:///tmp/app.zip", "https://user:password@example.com/app.zip"] as [String?] {
            #expect(throws: NSError.self) {
                try policy.admitInstallation(archiveURL: candidate.flatMap(URL.init(string:)))
            }
        }
    }
}
