import AppKit

/// Original procedural paper stock: periodic formation noise, fine tooth, and
/// gently curved fibers. A large tile avoids the visibly repeating TV-noise
/// appearance of the former small random bitmap. Generated once, never animated.
@MainActor enum PaperStockTexture {
    static let tile: NSImage = makeTile()

    private static func makeTile() -> NSImage {
        let side = 768
        var seed: UInt32 = 0x50415052
        func random() -> Double {
            seed = 1664525 &* seed &+ 1013904223
            return Double(seed) / Double(UInt32.max)
        }
        let coarseSide = 24, fineSide = 96
        let coarse = (0..<(coarseSide * coarseSide)).map { _ in random() * 2 - 1 }
        let fine = (0..<(fineSide * fineSide)).map { _ in random() * 2 - 1 }
        func noise(_ grid: [Double], count: Int, x: Int, y: Int) -> Double {
            let px = Double(x * count) / Double(side), py = Double(y * count) / Double(side)
            let ix = Int(px), iy = Int(py)
            let fx = px - Double(ix), fy = py - Double(iy)
            let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
            let a = grid[iy * count + ix], b = grid[iy * count + (ix + 1) % count]
            let c = grid[((iy + 1) % count) * count + ix], d = grid[((iy + 1) % count) * count + (ix + 1) % count]
            return (a + (b - a) * sx) * (1 - sy) + (c + (d - c) * sx) * sy
        }
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let formation = noise(coarse, count: coarseSide, x: x, y: y)
                let tooth = noise(fine, count: fineSide, x: x, y: y)
                let shade = UInt8(max(0, min(255, Int(165 + formation * 24 + tooth * 16 + (random() - 0.5) * 30))))
                let index = (y * side + x) * 4
                pixels[index] = shade; pixels[index + 1] = shade; pixels[index + 2] = shade
            }
        }
        pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: side, height: side,
                bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.setAllowsAntialiasing(true)
            for index in 0..<1900 {
                let x = random() * Double(side), y = random() * Double(side)
                let length = 8 + random() * 44
                let angle = random() * .pi * 2
                let dx = cos(angle) * length, dy = sin(angle) * length
                let bend = (random() - 0.5) * length * 0.6
                context.setLineWidth(0.35 + random() * 0.9)
                context.setStrokeColor(gray: index.isMultiple(of: 3) ? 1 : 0.08, alpha: 0.16 + random() * 0.28)
                // Wrap fibers as well as the noise lattice to avoid tile edges.
                for ox in [-side, 0, side] {
                    for oy in [-side, 0, side] {
                        let start = CGPoint(x: x + Double(ox), y: y + Double(oy))
                        context.move(to: start)
                        context.addQuadCurve(to: CGPoint(x: start.x + dx, y: start.y + dy),
                            control: CGPoint(x: start.x + dx / 2 - sin(angle) * bend, y: start.y + dy / 2 + cos(angle) * bend))
                        context.strokePath()
                    }
                }
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return NSImage(cgImage: image, size: NSSize(width: side / 2, height: side / 2))
    }
}
