import CoreGraphics
import Foundation

/// Static glass thickness. A rounded-rectangle height profile lit from the upper left:
/// bright specular bevel facing the light, softer returned light on the far side, a thin
/// inner refraction shadow, and a faint top sheen. It is a single cached premultiplied image,
/// not an outline: intensity depends on the edge normal and falls off into the glass.
enum GlassBevel {
    static func render(size: CGSize, radius: CGFloat, scale: CGFloat, strength: Double = 0.30) -> CGImage? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let scale = max(1, min(scale.isFinite ? scale : 1, 3))
        let width = Int(ceil(size.width * scale)), height = Int(ceil(size.height * scale))
        guard width > 0, height > 0, width <= 4000, height <= 4000 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let W = Double(size.width), H = Double(size.height)
        let r = Double(min(max(0, radius), min(size.width, size.height) / 2))
        let bevel = max(3, min(6, min(W, H) / 5.5))
        let lx = -0.55, ly = -0.835
        for row in 0..<height {
            let y = (Double(row) + 0.5) / Double(scale)
            for column in 0..<width {
                let x = (Double(column) + 0.5) / Double(scale)
                let px = x - W / 2, py = y - H / 2
                let qx = abs(px) - W / 2 + r, qy = abs(py) - H / 2 + r
                let ox = max(qx, 0), oy = max(qy, 0)
                let outside = hypot(ox, oy)
                let sdf = min(max(qx, qy), 0) + outside - r
                guard sdf < 0.5 else { continue }
                let coverage = min(1, 0.5 - sdf)
                let inside = max(0, -sdf)
                let sx = px < 0 ? -1.0 : 1.0, sy = py < 0 ? -1.0 : 1.0
                let nx: Double, ny: Double
                if outside > 0.0001 { nx = ox / outside * sx; ny = oy / outside * sy }
                else if qx > qy { nx = sx; ny = 0 } else { nx = 0; ny = sy }
                let a = nx * lx + ny * ly
                let facing = max(0, a), away = max(0, -a)
                // The bevel peaks a little inside the silhouette and fades to nothing right at the
                // window boundary, so the highlight never looks sliced off by the window edge.
                let rim = smoothstep(inside / 1.4)
                let edge = (1 - min(1, inside / bevel)) * rim
                let spec = pow(facing, 1.7) * pow(edge, 2.1) * 0.85
                let soft = facing * pow(edge, 2.4) * 0.14
                let back = pow(away, 1.5) * pow(edge, 2.6) * 0.36
                let hairline = exp(-pow((inside - 1.3) / 0.9, 2)) * (0.07 + 0.25 * facing)
                let vy = y / H
                let sheen = vy < 0.30 ? 0.05 * pow(1 - vy / 0.30, 2.0) * min(1, inside / 2) : 0
                let white = min(0.95, (spec + soft + back + hairline + sheen) * strength)
                let dark = 0.0
                let alpha = (white + dark * (1 - white)) * coverage
                let i = (row * width + column) * 4
                let value = UInt8(min(255, (white * coverage) * 255 + 0.5))
                bytes[i] = value; bytes[i + 1] = value; bytes[i + 2] = value
                bytes[i + 3] = UInt8(min(255, alpha * 255 + 0.5))
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func smoothstep(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }
}
