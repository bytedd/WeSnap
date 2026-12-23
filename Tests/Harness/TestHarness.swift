import Cocoa
import Foundation

enum TestSuiteKind: String, CaseIterable, Hashable {
    case unit
    case integration
    case ui
    case e2e
    case perf
}

struct TestFailureAbort: Error {}

struct TestSkipSignal: Error {
    let reason: String
}

struct TestCase {
    let suite: TestSuiteKind
    let name: String
    let body: @MainActor () throws -> Void

    var fullName: String { "\(suite.rawValue)/\(name)" }
}

struct TestCLIOptions {
    var suites: Set<TestSuiteKind> = [.unit, .integration, .ui, .e2e]
    var filter: String? = nil
    var listOnly: Bool = false
    var repeatCount: Int = 1
    var shuffle: Bool = false
    var seed: UInt64? = nil
    var strictEnv: Bool = false
    var includePerf: Bool = false

    static func parse(_ args: [String]) -> TestCLIOptions {
        var opts = TestCLIOptions()
        var explicitSuites: Set<TestSuiteKind> = []
        var i = 1
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--list":
                opts.listOnly = true
            case "--shuffle":
                opts.shuffle = true
            case "--strict-env":
                opts.strictEnv = true
            case "--perf":
                opts.includePerf = true
            case "--suite":
                if i + 1 < args.count {
                    i += 1
                    for part in args[i].split(separator: ",") {
                        if let kind = TestSuiteKind(rawValue: String(part).lowercased()) {
                            explicitSuites.insert(kind)
                        }
                    }
                }
            case "--filter":
                if i + 1 < args.count {
                    i += 1
                    opts.filter = args[i]
                }
            case "--repeat":
                if i + 1 < args.count {
                    i += 1
                    if let n = Int(args[i]), n >= 1 {
                        opts.repeatCount = n
                    }
                }
            case "--seed":
                if i + 1 < args.count {
                    i += 1
                    if let s = UInt64(args[i]) {
                        opts.seed = s
                    }
                }
            default:
                break
            }
            i += 1
        }
        if !explicitSuites.isEmpty {
            opts.suites = explicitSuites
        } else if opts.includePerf {
            opts.suites = [.perf]
        }
        return opts
    }
}

private struct DeterministicPRNG: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

@MainActor
final class TestRunner {
    static let shared = TestRunner()

    private(set) var strictEnv: Bool = false
    private(set) var totalPassed: Int = 0
    private(set) var totalFailed: Int = 0
    private(set) var totalSkipped: Int = 0
    private(set) var totalAssertions: Int = 0

    private var currentCaseFailures: Int = 0
    private var currentSuiteName: String?
    private var registeredCases: [TestCase] = []

    private init() {}

    func register(_ suite: TestSuiteKind, _ name: String, _ body: @escaping @MainActor () throws -> Void) {
        registeredCases.append(TestCase(suite: suite, name: name, body: body))
    }

    func recordPass() {
        totalAssertions += 1
    }

    func recordFailure(_ message: String, file: String, line: Int) {
        totalAssertions += 1
        currentCaseFailures += 1
        let fileName = URL(fileURLWithPath: file).lastPathComponent
        fputs("  [FAIL] \(message) (\(fileName):\(line))\n", stderr)
    }

    private func setUpCase() {
        let suiteName = "com.wesnap.tests.\(UUID().uuidString)"
        currentSuiteName = suiteName
        if let isolatedDefaults = UserDefaults(suiteName: suiteName) {
            AppSettings.shared.configureStorageForTesting(isolatedDefaults)
            HotKeyManager.shared.configureStorageForTesting(isolatedDefaults)
        }
        AppSettings.shared.onMenuBarVisibilityChanged = nil
        HotKeyManager.shared.onTrigger = nil
        HotKeyManager.shared.onComboChanged = nil
        WatermarkRenderer.invalidateImageCache()
        ImageExportHelper.configurePasteboardForTesting(nil)
        ToastHUD.dismissImmediately()
        PinnedWindow.closeAll()
        OCRResultPanel.closeAll()
        PreferencesWindow.closeIfOpen()
    }

    private func tearDownCase() {
        ToastHUD.dismissImmediately()
        PinnedWindow.closeAll()
        OCRResultPanel.closeAll()
        PreferencesWindow.closeIfOpen()
        HotKeyManager.shared.unregister()
        HotKeyManager.shared.onTrigger = nil
        HotKeyManager.shared.onComboChanged = nil
        AppSettings.shared.onMenuBarVisibilityChanged = nil
        ImageExportHelper.configurePasteboardForTesting(nil)
        WatermarkRenderer.invalidateImageCache()
        if let suiteName = currentSuiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            currentSuiteName = nil
        }
    }

    func execute(options: TestCLIOptions) -> Int32 {
        strictEnv = options.strictEnv

        var selected = registeredCases.filter { options.suites.contains($0.suite) }
        if let filter = options.filter, !filter.isEmpty {
            let needle = filter.lowercased()
            selected = selected.filter { $0.fullName.lowercased().contains(needle) }
        }

        if options.listOnly {
            for tc in selected {
                print(tc.fullName)
            }
            print("Total: \(selected.count) test cases")
            return 0
        }

        guard !selected.isEmpty else {
            fputs("No test cases matched options (suites=\(options.suites.map(\.rawValue).sorted()), filter=\(options.filter ?? "nil")).\n", stderr)
            return 2
        }

        let resolvedSeed: UInt64
        if options.shuffle {
            resolvedSeed = options.seed ?? UInt64(Date().timeIntervalSinceReferenceDate * 1_000_000)
            print("Shuffle enabled (seed=\(resolvedSeed))")
        } else {
            resolvedSeed = options.seed ?? 0
        }

        let suiteStart = CFAbsoluteTimeGetCurrent()
        for round in 1...options.repeatCount {
            if options.repeatCount > 1 {
                print("=== Round \(round)/\(options.repeatCount) ===")
            }
            var ordered = selected
            if options.shuffle {
                var rng = DeterministicPRNG(seed: resolvedSeed &+ UInt64(round - 1))
                ordered.shuffle(using: &rng)
            }

            for tc in ordered {
                runSingleCase(tc)
            }
        }

        let totalMs = (CFAbsoluteTimeGetCurrent() - suiteStart) * 1000.0
        print("------------------------------------------------------------")
        print(String(
            format: "WeSnap Test Summary: %d passed, %d failed, %d skipped (%d assertions, %.1f ms)",
            totalPassed, totalFailed, totalSkipped, totalAssertions, totalMs
        ))
        return totalFailed == 0 ? 0 : 1
    }

    private func runSingleCase(_ tc: TestCase) {
        currentCaseFailures = 0
        setUpCase()
        defer { tearDownCase() }

        let start = CFAbsoluteTimeGetCurrent()
        var skipReason: String? = nil
        do {
            try tc.body()
        } catch is TestFailureAbort {
            // Failure already recorded by require/requireTrue
        } catch let skip as TestSkipSignal {
            skipReason = skip.reason
        } catch {
            recordFailure("Uncaught error: \(error)", file: #filePath, line: #line)
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        if let reason = skipReason, currentCaseFailures == 0 {
            totalSkipped += 1
            print(String(format: "[SKIP] %-64s (%.1f ms) — %@", (tc.fullName as NSString).utf8String!, elapsedMs, reason))
        } else if currentCaseFailures == 0 {
            totalPassed += 1
            print(String(format: "[PASS] %-64s (%.1f ms)", (tc.fullName as NSString).utf8String!, elapsedMs))
        } else {
            totalFailed += 1
            print(String(format: "[FAIL] %-64s (%.1f ms)", (tc.fullName as NSString).utf8String!, elapsedMs))
        }
    }
}
