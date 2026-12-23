import Cocoa
import Foundation

// MARK: - Type-Safe Assertions

@MainActor
func expect(
    _ condition: @autoclosure () -> Bool,
    _ message: String = "Condition failed",
    file: String = #filePath,
    line: Int = #line
) {
    if condition() {
        TestRunner.shared.recordPass()
    } else {
        TestRunner.shared.recordFailure(message, file: file, line: line)
    }
}

@MainActor
func expectEqual<T: Equatable>(
    _ actual: T,
    _ expected: T,
    _ message: String = "",
    file: String = #filePath,
    line: Int = #line
) {
    if actual == expected {
        TestRunner.shared.recordPass()
    } else {
        let prefix = message.isEmpty ? "Values not equal" : message
        TestRunner.shared.recordFailure("\(prefix) (expected: \(expected), got: \(actual))", file: file, line: line)
    }
}

@MainActor
func expectNotEqual<T: Equatable>(
    _ actual: T,
    _ unexpected: T,
    _ message: String = "",
    file: String = #filePath,
    line: Int = #line
) {
    if actual != unexpected {
        TestRunner.shared.recordPass()
    } else {
        let prefix = message.isEmpty ? "Values unexpectedly equal" : message
        TestRunner.shared.recordFailure("\(prefix) (unexpected: \(unexpected))", file: file, line: line)
    }
}

@MainActor
func expectClose(
    _ actual: CGFloat,
    _ expected: CGFloat,
    accuracy: CGFloat = 1e-3,
    _ message: String = "",
    file: String = #filePath,
    line: Int = #line
) {
    if abs(actual - expected) <= accuracy {
        TestRunner.shared.recordPass()
    } else {
        let prefix = message.isEmpty ? "Float values not within tolerance" : message
        TestRunner.shared.recordFailure("\(prefix) (expected: \(expected) ± \(accuracy), got: \(actual))", file: file, line: line)
    }
}

@MainActor
func expectClose(
    _ actual: Double,
    _ expected: Double,
    accuracy: Double = 1e-3,
    _ message: String = "",
    file: String = #filePath,
    line: Int = #line
) {
    if abs(actual - expected) <= accuracy {
        TestRunner.shared.recordPass()
    } else {
        let prefix = message.isEmpty ? "Double values not within tolerance" : message
        TestRunner.shared.recordFailure("\(prefix) (expected: \(expected) ± \(accuracy), got: \(actual))", file: file, line: line)
    }
}

@MainActor
@discardableResult
func require<T>(
    _ value: T?,
    _ message: String = "Expected non-nil value",
    file: String = #filePath,
    line: Int = #line
) throws -> T {
    if let unwrapped = value {
        TestRunner.shared.recordPass()
        return unwrapped
    }
    TestRunner.shared.recordFailure(message, file: file, line: line)
    throw TestFailureAbort()
}

@MainActor
func requireTrue(
    _ condition: @autoclosure () -> Bool,
    _ message: String,
    file: String = #filePath,
    line: Int = #line
) throws {
    if condition() {
        TestRunner.shared.recordPass()
        return
    }
    TestRunner.shared.recordFailure(message, file: file, line: line)
    throw TestFailureAbort()
}

@MainActor
func skipOrFailInStrictEnv(
    _ reason: String,
    file: String = #filePath,
    line: Int = #line
) throws -> Never {
    if TestRunner.shared.strictEnv {
        TestRunner.shared.recordFailure("[STRICT-ENV] Required system capability unavailable: \(reason)", file: file, line: line)
        throw TestFailureAbort()
    }
    throw TestSkipSignal(reason: reason)
}

/// Event-driven polling wait replacing fragile fixed `RunLoop.current.run(until:)` sleeps.
@MainActor
func expectEventually(
    timeout: TimeInterval = 1.0,
    pollInterval: TimeInterval = 0.01,
    _ message: String,
    file: String = #filePath,
    line: Int = #line,
    condition: @MainActor () -> Bool
) {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(pollInterval))
    }
    if condition() {
        TestRunner.shared.recordPass()
    } else {
        TestRunner.shared.recordFailure("\(message) (timed out after \(String(format: "%.2f", timeout))s)", file: file, line: line)
    }
}

// MARK: - Pixel-Level Verification Helpers

struct RGBAPixel: Equatable {
    let r: UInt8
    let g: UInt8
    let b: UInt8
    let a: UInt8
}

func readRGBABytes(from image: CGImage) -> [UInt8] {
    let w = image.width
    let h = image.height
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    let cs = WeSnapTheme.sRGBColorSpace
    let bi = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: bi) else {
        return buf
    }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return buf
}

func readPixelRGBA(from image: CGImage, x: Int, yTop: Int) -> RGBAPixel {
    let buf = readRGBABytes(from: image)
    let cx = max(0, min(image.width - 1, x))
    let cy = max(0, min(image.height - 1, yTop))
    let off = (cy * image.width + cx) * 4
    return RGBAPixel(r: buf[off], g: buf[off + 1], b: buf[off + 2], a: buf[off + 3])
}

func countDifferingPixels(
    between a: CGImage,
    and b: CGImage,
    in rectTopLeft: CGRect? = nil,
    channelTolerance: Int = 2
) -> Int {
    guard a.width == b.width, a.height == b.height else { return max(a.width * a.height, b.width * b.height) }
    let w = a.width
    let h = a.height
    let bufA = readRGBABytes(from: a)
    let bufB = readRGBABytes(from: b)

    let x0 = max(0, min(w, Int(rectTopLeft?.minX.rounded(.down) ?? 0)))
    let y0 = max(0, min(h, Int(rectTopLeft?.minY.rounded(.down) ?? 0)))
    let x1 = max(x0, min(w, Int(rectTopLeft?.maxX.rounded(.up) ?? CGFloat(w))))
    let y1 = max(y0, min(h, Int(rectTopLeft?.maxY.rounded(.up) ?? CGFloat(h))))

    var diffCount = 0
    for y in y0..<y1 {
        let row = y * w * 4
        for x in x0..<x1 {
            let off = row + x * 4
            if abs(Int(bufA[off]) - Int(bufB[off])) > channelTolerance
                || abs(Int(bufA[off + 1]) - Int(bufB[off + 1])) > channelTolerance
                || abs(Int(bufA[off + 2]) - Int(bufB[off + 2])) > channelTolerance
                || abs(Int(bufA[off + 3]) - Int(bufB[off + 3])) > channelTolerance {
                diffCount += 1
            }
        }
    }
    return diffCount
}

@MainActor
func expectPixelClose(
    _ image: CGImage,
    x: Int,
    yTop: Int,
    r: UInt8,
    g: UInt8,
    b: UInt8,
    a: UInt8 = 255,
    tolerance: Int = 6,
    _ message: String = "",
    file: String = #filePath,
    line: Int = #line
) {
    let px = readPixelRGBA(from: image, x: x, yTop: yTop)
    let ok = abs(Int(px.r) - Int(r)) <= tolerance
        && abs(Int(px.g) - Int(g)) <= tolerance
        && abs(Int(px.b) - Int(b)) <= tolerance
        && abs(Int(px.a) - Int(a)) <= tolerance
    if ok {
        TestRunner.shared.recordPass()
    } else {
        let prefix = message.isEmpty ? "Pixel mismatch at (\(x), \(yTop))" : message
        TestRunner.shared.recordFailure(
            "\(prefix) (expected rgba(\(r),\(g),\(b),\(a)) ±\(tolerance), got rgba(\(px.r),\(px.g),\(px.b),\(px.a)))",
            file: file,
            line: line
        )
    }
}
