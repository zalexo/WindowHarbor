import Foundation
import Sparkle

// Deliberately do not create NSApplication, SPUUpdater or an updater controller.
// Loading the class proves the embedded framework resolves without any update check,
// window observation, Accessibility prompt, profile IO or Keychain operation.
let framework = Bundle(for: SPUUpdater.self)
guard CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--expect-framework" else {
    fputs("Usage: SparklePackagingProbe --expect-framework PATH\n", stderr)
    exit(1)
}
let expectedURL = URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath()
guard framework.bundleURL.resolvingSymlinksInPath() == expectedURL else {
    fputs("Sparkle was loaded from outside the extracted probe bundle\n", stderr)
    exit(1)
}
guard framework.bundleIdentifier == "org.sparkle-project.Sparkle",
      let version = framework.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
    fputs("Unexpected Sparkle framework metadata\n", stderr)
    exit(1)
}
print("Loaded Sparkle \(version)")
