import Foundation

/// Reusable scratch buffers for `GIFLZWCodec.encode` eliminating ~48 KB per-frame heap churn.
final class GIFLZWEncoderScratch {
    static let tableSize = 8192
    var keys = [Int32](repeating: -1, count: tableSize)
    var vals = [Int16](repeating: 0, count: tableSize)
    var subBlock = [UInt8](repeating: 0, count: 256)

    func resetTable() {
        _ = keys.withUnsafeMutableBufferPointer { buf in
            memset(buf.baseAddress!, 0xFF, Self.tableSize * MemoryLayout<Int32>.size)
        }
    }
}

/// Fast pure-CPU GIF89a LZW encoder & bounds-checked decoder with flat open-addressing hash table.
enum GIFLZWCodec {
    static func encode(
        indices: UnsafePointer<UInt8>,
        count: Int,
        minCodeSize: Int = 8,
        scratch: GIFLZWEncoderScratch? = nil
    ) -> [UInt8] {
        let localScratch = scratch ?? GIFLZWEncoderScratch()
        localScratch.resetTable()

        var out = [UInt8]()
        out.reserveCapacity(max(64, count / 3))
        out.append(UInt8(minCodeSize))

        let clearCode = 1 << minCodeSize
        let eoiCode = clearCode + 1
        var nextCode = eoiCode + 1
        var codeSize = minCodeSize + 1
        var maxCode = (1 << codeSize) - 1

        let tableSize = GIFLZWEncoderScratch.tableSize
        let tableMask = tableSize - 1

        var bitBuf: UInt32 = 0
        var bitCount = 0
        var subLen = 0

        @inline(__always) func flushSubBlock() {
            if subLen > 0 {
                out.append(UInt8(subLen))
                out.append(contentsOf: localScratch.subBlock[0..<subLen])
                subLen = 0
            }
        }

        @inline(__always) func emit(_ code: Int) {
            bitBuf |= UInt32(code) << bitCount
            bitCount += codeSize
            while bitCount >= 8 {
                localScratch.subBlock[subLen] = UInt8(bitBuf & 0xFF)
                subLen += 1
                if subLen == 255 { flushSubBlock() }
                bitBuf >>= 8
                bitCount -= 8
            }
        }

        emit(clearCode)
        if count > 0 {
            var prefix = Int(indices[0])
            for i in 1..<count {
                let suffix = Int(indices[i])
                let key = Int32((prefix << 8) | suffix)
                var slot = Int((UInt32(bitPattern: key) &* 2654435761) >> 19) & tableMask
                var found = -1
                while true {
                    let k = localScratch.keys[slot]
                    if k == key {
                        found = Int(localScratch.vals[slot])
                        break
                    } else if k == -1 {
                        break
                    }
                    slot = (slot + 1) & tableMask
                }
                if found != -1 {
                    prefix = found
                } else {
                    emit(prefix)
                    if nextCode < 4096 {
                        localScratch.keys[slot] = key
                        localScratch.vals[slot] = Int16(nextCode)
                        nextCode += 1
                        if nextCode > maxCode + 1 && codeSize < 12 {
                            codeSize += 1
                            maxCode = (1 << codeSize) - 1
                        }
                    } else {
                        emit(clearCode)
                        localScratch.resetTable()
                        nextCode = eoiCode + 1
                        codeSize = minCodeSize + 1
                        maxCode = (1 << codeSize) - 1
                    }
                    prefix = suffix
                }
            }
            emit(prefix)
            // Keep eoiCode bit-width synchronized with standard GIF decoders when final code crosses a power-of-2 boundary.
            if nextCode == maxCode + 1 && codeSize < 12 {
                codeSize += 1
            }
        }
        emit(eoiCode)
        if bitCount > 0 {
            localScratch.subBlock[subLen] = UInt8(bitBuf & 0xFF)
            subLen += 1
        }
        flushSubBlock()
        out.append(0)
        return out
    }

    static func decode(lzwBlock: UnsafePointer<UInt8>, byteCount: Int, expectedPixels: Int) -> [UInt8] {
        guard expectedPixels > 0 else { return [] }
        guard byteCount >= 2 else { return [UInt8](repeating: 0, count: expectedPixels) }
        let minCodeSize = Int(lzwBlock[0])
        // Guard against corrupted LZW minCodeSize (> 8 would overflow UInt8(i) / suffix bounds).
        guard (2...8).contains(minCodeSize) else {
            return [UInt8](repeating: 0, count: expectedPixels)
        }
        let clearCode = 1 << minCodeSize
        let eoiCode = clearCode + 1

        var out = [UInt8]()
        out.reserveCapacity(expectedPixels)

        var prefix = [Int16](repeating: -1, count: 4096)
        var suffix = [UInt8](repeating: 0, count: 4096)
        var stack = [UInt8](repeating: 0, count: 4096)
        for i in 0..<clearCode { suffix[i] = UInt8(i) }

        var codeSize = minCodeSize + 1
        var nextCode = eoiCode + 1
        var oldCode = -1
        var firstChar: UInt8 = 0

        var pos = 1
        var subRemaining = 0
        var bitBuf: UInt32 = 0
        var bitCount = 0

        @inline(__always) func nextCodeValue() -> Int? {
            while bitCount < codeSize {
                if subRemaining == 0 {
                    if pos >= byteCount { return nil }
                    subRemaining = Int(lzwBlock[pos])
                    pos += 1
                    if subRemaining == 0 { return nil }
                }
                if pos >= byteCount { return nil }
                bitBuf |= UInt32(lzwBlock[pos]) << bitCount
                pos += 1
                subRemaining -= 1
                bitCount += 8
            }
            let mask = UInt32((1 << codeSize) - 1)
            let code = Int(bitBuf & mask)
            bitBuf >>= codeSize
            bitCount -= codeSize
            return code
        }

        while out.count < expectedPixels, let code = nextCodeValue() {
            if code == clearCode {
                codeSize = minCodeSize + 1
                nextCode = eoiCode + 1
                oldCode = -1
                continue
            }
            if code == eoiCode { break }
            if oldCode == -1 {
                if code < clearCode {
                    let b = UInt8(code)
                    out.append(b)
                    firstChar = b
                    oldCode = code
                }
                continue
            }
            // Reject out-of-dictionary corrupted codes before dereferencing prefix/suffix tables.
            guard code <= nextCode else { break }

            var inCode = code
            var sp = 0
            if code == nextCode {
                stack[sp] = firstChar
                sp += 1
                inCode = oldCode
            }
            while inCode >= clearCode && sp < 4095 {
                stack[sp] = suffix[inCode]
                sp += 1
                inCode = Int(prefix[inCode])
            }
            if inCode >= 0 && inCode < clearCode {
                firstChar = suffix[inCode]
                stack[sp] = firstChar
                sp += 1
            }
            while sp > 0 && out.count < expectedPixels {
                sp -= 1
                out.append(stack[sp])
            }
            if nextCode < 4096 {
                prefix[nextCode] = Int16(oldCode)
                suffix[nextCode] = firstChar
                nextCode += 1
                if nextCode == (1 << codeSize) && codeSize < 12 {
                    codeSize += 1
                }
            }
            oldCode = code
        }
        if out.count < expectedPixels {
            out.append(contentsOf: repeatElement(0, count: expectedPixels - out.count))
        }
        return out
    }
}
