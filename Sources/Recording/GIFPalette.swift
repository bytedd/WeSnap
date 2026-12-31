import Foundation

/// Shared 255-color UI-optimized global palette (6x6x6 cube + 39 neutral grays, index 255 = transparent)
/// and precomputed 32 KB 5-5-5 RGB -> PaletteIndex LUT for O(1) quantization.
enum GIFPalette {
    static let transparentIndex: UInt8 = 255

    static let rgbTable: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 256 * 3)
        var idx = 0
        // 216-color 6x6x6 uniform cube
        for r in 0..<6 {
            let rv = UInt8((r * 255 + 2) / 5)
            for g in 0..<6 {
                let gv = UInt8((g * 255 + 2) / 5)
                for b in 0..<6 {
                    let bv = UInt8((b * 255 + 2) / 5)
                    table[idx * 3] = rv
                    table[idx * 3 + 1] = gv
                    table[idx * 3 + 2] = bv
                    idx += 1
                }
            }
        }
        // 39 smooth neutral gray shades (index 216..254) for crisp light/dark desktop UI & text
        for i in 0..<39 {
            let v = UInt8(((i + 1) * 255) / 40)
            table[(216 + i) * 3] = v
            table[(216 + i) * 3 + 1] = v
            table[(216 + i) * 3 + 2] = v
        }
        // Index 255 reserved for transparency
        table[255 * 3] = 0
        table[255 * 3 + 1] = 0
        table[255 * 3 + 2] = 0
        return table
    }()

    /// 32 KB LUT mapping 15-bit (r5 << 10 | g5 << 5 | b5) to nearest palette index 0...254.
    /// Uses separable closed-form 6x6x6 cube projection + 39-gray comparison (identical result, >6x faster init).
    static let lut555: [UInt8] = {
        let pal = rgbTable
        var lut = [UInt8](repeating: 0, count: 32768)
        for r5 in 0..<32 {
            let r8 = (r5 << 3) | (r5 >> 2)
            let rCube = (r8 * 5 + 127) / 255
            let drCube = r8 - Int(pal[(rCube * 36) * 3])
            let drCubeSq = drCube * drCube
            for g5 in 0..<32 {
                let g8 = (g5 << 3) | (g5 >> 2)
                let gCube = (g8 * 5 + 127) / 255
                let dgCube = g8 - Int(pal[(gCube * 6) * 3 + 1])
                let drgCubeSq = drCubeSq + dgCube * dgCube
                for b5 in 0..<32 {
                    let b8 = (b5 << 3) | (b5 >> 2)
                    let bCube = (b8 * 5 + 127) / 255
                    let cubeIdx = rCube * 36 + gCube * 6 + bCube
                    let dbCube = b8 - Int(pal[cubeIdx * 3 + 2])
                    var bestIdx = cubeIdx
                    var bestDist = drgCubeSq + dbCube * dbCube

                    if bestDist > 0 {
                        for p in 216..<255 {
                            let gv = Int(pal[p * 3])
                            let dr = r8 - gv
                            let dg = g8 - gv
                            let db = b8 - gv
                            let d = dr * dr + dg * dg + db * db
                            if d < bestDist {
                                bestDist = d
                                bestIdx = p
                                if d == 0 { break }
                            }
                        }
                    }
                    lut[(r5 << 10) | (g5 << 5) | b5] = UInt8(bestIdx)
                }
            }
        }
        return lut
    }()

    /// Area-averaging RGB downscaler for indexed GIF canvases so UI text and thin borders remain legible
    /// in Balanced (0.75x) and Compact (0.50x) presets instead of losing 1px strokes to nearest-neighbor sampling.
    static func downscaleIndexedCanvas(
        src: UnsafePointer<UInt8>,
        srcW: Int,
        srcH: Int,
        dst: UnsafeMutablePointer<UInt8>,
        dstW: Int,
        dstH: Int
    ) {
        let pal = rgbTable
        let lut = lut555
        pal.withUnsafeBufferPointer { palBuf in
            lut.withUnsafeBufferPointer { lutBuf in
                guard let palPtr = palBuf.baseAddress, let lutPtr = lutBuf.baseAddress else { return }
                for ty in 0..<dstH {
                    let sy0 = (ty * srcH) / dstH
                    let sy1 = max(sy0 + 1, min(srcH, ((ty + 1) * srcH) / dstH))
                    let dstRow = ty * dstW
                    for tx in 0..<dstW {
                        let sx0 = (tx * srcW) / dstW
                        let sx1 = max(sx0 + 1, min(srcW, ((tx + 1) * srcW) / dstW))
                        if sx1 - sx0 == 1 && sy1 - sy0 == 1 {
                            dst[dstRow + tx] = src[sy0 * srcW + sx0]
                        } else {
                            var sumR = 0, sumG = 0, sumB = 0, count = 0
                            for sy in sy0..<sy1 {
                                let srcRow = sy * srcW
                                for sx in sx0..<sx1 {
                                    let pOff = Int(src[srcRow + sx]) * 3
                                    sumR += Int(palPtr[pOff])
                                    sumG += Int(palPtr[pOff + 1])
                                    sumB += Int(palPtr[pOff + 2])
                                    count += 1
                                }
                            }
                            let half = count >> 1
                            let r5 = ((sumR + half) / count) >> 3
                            let g5 = ((sumG + half) / count) >> 3
                            let b5 = ((sumB + half) / count) >> 3
                            dst[dstRow + tx] = lutPtr[(r5 << 10) | (g5 << 5) | b5]
                        }
                    }
                }
            }
        }
    }
}
