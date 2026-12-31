import Cocoa
import Foundation

@MainActor
private func runTestMain() -> Int32 {
    _ = NSApplication.shared

    // L0 Pure Unit Suites
    AnnotationTests.registerAll()
    PixelSamplerTests.registerAll()
    OCRLogicTests.registerAll()
    WatermarkTests.registerAll()
    RecordingLogicTests.registerAll()
    PolicyAndHotKeyTests.registerAll()
    HardeningRegressionTests.registerAll()

    // L1 Component & Controlled I/O Integration Suites
    GIFEncoderTests.registerAll()
    MP4CompressorTests.registerAll()
    SettingsAndClipboardTests.registerAll()
    OverlayStateMachineTests.registerAll()

    // L2 Headless AppKit UI & Lifecycle Suites
    PreferencesUITests.registerAll()
    ToolbarAndOCRUITests.registerAll()
    LifecycleAndPolicyUITests.registerAll()

    // L3 Live System E2E Suites (explicit PASS / SKIP / --strict-env FAIL)
    SystemServicesE2ETests.registerAll()

    // L4 Release-Mode Benchmarks (opt-in via --perf or --suite perf)
    PerformanceBenchmarks.registerAll()

    let options = TestCLIOptions.parse(CommandLine.arguments)
    return TestRunner.shared.execute(options: options)
}

let exitCode = MainActor.assumeIsolated {
    runTestMain()
}
exit(exitCode)
