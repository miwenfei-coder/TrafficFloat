import CoreGraphics
import Foundation

// Original implementation informed by these techniques, not vendored library code:
// https://github.com/samasante/liquid-glass/blob/main/src/displacement.ts
// (distance-to-edge, directional sheen and inward glow)
// https://github.com/ybouane/liquidglass/blob/main/src/shaders.ts
// (rounded surface normals and separate body/rim lighting)
// This paints a virtual backlight contribution only. The system still blurs the real
// desktop; this code does not capture or refract desktop pixels.
struct GlassLightRGB: Equatable {
    var red: Double
    var green: Double
    var blue: Double
}

struct GlassLightSource: Equatable {
    var id: String
    var center: CGPoint
    var color: GlassLightRGB
}

struct GlassLightSample {
    var body: Double
    var rim: Double
    var alpha: Double
    var whiteMix: Double
    static let clear = GlassLightSample(body: 0, rim: 0, alpha: 0, whiteMix: 0)
}

struct GlassLightBitmap {
    var image: CGImage
    /// Top-left coordinates within the whole glass panel.
    var rect: CGRect
}

enum GlassLightField {
    static let reach: CGFloat = 60

    static func sample(at point: CGPoint, size: CGSize, radius: CGFloat,
                       source: GlassLightSource) -> GlassLightSample {
        guard size.width > 0, size.height > 0 else { return .clear }
        let px = Double(point.x - size.width / 2)
        let py = Double(point.y - size.height / 2)
        let r = Double(min(max(0, radius), min(size.width, size.height) / 2))
        let qx = abs(px) - Double(size.width / 2) + r
        let qy = abs(py) - Double(size.height / 2) + r
        let ox = max(qx, 0), oy = max(qy, 0)
        let outside = hypot(ox, oy)
        let sdf = min(max(qx, qy), 0) + outside - r
        guard sdf <= 0 else { return .clear }
        let inside = -sdf

        let dx = Double(point.x - source.center.x)
        let dy = Double(point.y - source.center.y)
        let distance2 = dx * dx + dy * dy
        let distance = sqrt(distance2)
        guard distance < Double(reach) else { return .clear }
        // Feather the finite support, so cached image tiles have no visible boundary.
        let feather = smoothstep((Double(reach) - distance) / 16)
        func gaussian(_ spread: Double) -> Double {
            exp(-distance2 / (2 * spread * spread))
        }

        // Soft coloured light mass (like a blurred aurora blob): smooth, wide, saturated,
        // no hot white centre. Brightest at the lamp centre, long gentle falloff.
        // Isotropic point-light falloff: intensity depends ONLY on distance from the lamp,
        // so it spreads as concentric circles.
        let u = distance / 13
        let near = 1 / pow(1 + u * u, 1.55)
        let hot = gaussian(4.2)
        let body = (1.62 * near + 0.58 * gaussian(7)) * feather

        // Rounded-rectangle outward normal. Corners curve rather than receiving a
        // uniform stroke. Ray direction and distance both come from the SAME lamp.
        let nx: Double, ny: Double
        if outside > 0.0001 {
            nx = ox / outside * (px < 0 ? -1 : 1)
            ny = oy / outside * (py < 0 ? -1 : 1)
        } else if qx > qy {
            nx = px < 0 ? -1 : 1; ny = 0
        } else {
            nx = 0; ny = py < 0 ? -1 : 1
        }
        let rayLength = sqrt(distance2 + 8 * 8) // virtual light depth
        let facing = max(0, (nx * dx + ny * dy) / rayLength)
        let edgeBand = exp(-pow(inside / 2.1, 2))
        let edgeDiffusion = exp(-inside / 6.5)
        let rim = (1.3 * edgeBand * (0.22 + 0.78 * facing)
                   + 0.22 * edgeDiffusion) * gaussian(15) * feather
        // A small, broader returned-light contribution belongs to that lamp too.
        let returnedLight = 0.0
        let energy = body + rim + returnedLight
        return GlassLightSample(body: body, rim: rim,
                                alpha: min(0.94, 1 - exp(-energy * 1.32)),
                                whiteMix: min(0.5, 0.55 * hot * hot + 0.03 * rim))
    }

    static func render(size: CGSize, radius: CGFloat, source: GlassLightSource,
                       scale: CGFloat) -> GlassLightBitmap? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              source.center.x.isFinite, source.center.y.isFinite else { return nil }
        let scale = max(1, min(scale.isFinite ? scale : 1, 3))
        let bounds = CGRect(origin: .zero, size: size)
        let crop = CGRect(x: source.center.x - reach, y: source.center.y - reach,
                          width: reach * 2, height: reach * 2).intersection(bounds)
        guard !crop.isNull, !crop.isEmpty else { return nil }
        // Align origin to device pixels so a layer never resamples a half-pixel tile.
        let minX = floor(crop.minX * scale) / scale
        let minY = floor(crop.minY * scale) / scale
        let width = Int(ceil((crop.maxX - minX) * scale))
        let height = Int(ceil((crop.maxY - minY) * scale))
        guard width > 0, height > 0, width <= 1024, height <= 1024 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let components = [source.color.red, source.color.green, source.color.blue]
        for row in 0..<height {
            for column in 0..<width {
                let point = CGPoint(x: minX + (CGFloat(column) + 0.5) / scale,
                                    y: minY + (CGFloat(row) + 0.5) / scale)
                let value = sample(at: point, size: size, radius: radius, source: source)
                guard value.alpha > 0 else { continue }
                let index = (row * width + column) * 4
                for channel in 0..<3 {
                    let color = components[channel] * (1 - value.whiteMix) + value.whiteMix
                    bytes[index + channel] = UInt8((min(1, max(0, color)) * value.alpha * 255).rounded())
                }
                bytes[index + 3] = UInt8((value.alpha * 255).rounded())
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8,
                                  bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent) else { return nil }
        return GlassLightBitmap(image: image,
                                rect: CGRect(x: minX, y: minY,
                                             width: CGFloat(width) / scale, height: CGFloat(height) / scale))
    }

    /// Premultiplied float RGBA for one lamp over the whole glass (row-major, top-left origin).
    struct Field {
        var width: Int
        var height: Int
        var scale: CGFloat
        var data: [Float]
        /// Top-left of this tile inside the whole glass, in points.
        var originX: CGFloat = 0
        var originY: CGFloat = 0
        /// Whole-glass size in pixels; tiles are composited into this space.
        var fullWidth: Int = 0
        var fullHeight: Int = 0
        /// Unit hue vector of the lamp colour, for hue-aware mixing.
        var hueX: Float = 0
        var hueY: Float = 0
    }

    struct MixItem {
        var field: Field
        var weight: Float
        var dx: Int = 0
        var dy: Int = 0
    }

    private static func hsv(_ r: Float, _ g: Float, _ b: Float) -> (h: Float, s: Float, v: Float) {
        let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
        var h: Float = 0
        if d > 1e-6 {
            if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        return (h, mx > 0 ? d / mx : 0, mx)
    }

    private static func rgb(h: Float, s: Float, v: Float) -> (Float, Float, Float) {
        let hh = (h - floor(h)) * 6
        let c = v * s
        let x = c * (1 - abs(hh.truncatingRemainder(dividingBy: 2) - 1))
        let m = v - c
        let t: (Float, Float, Float)
        switch Int(hh) {
        case 0: t = (c, x, 0)
        case 1: t = (x, c, 0)
        case 2: t = (0, c, x)
        case 3: t = (0, x, c)
        case 4: t = (x, 0, c)
        default: t = (c, 0, x)
        }
        return (t.0 + m, t.1 + m, t.2 + m)
    }

    static func renderField(size: CGSize, radius: CGFloat, source: GlassLightSource,
                            scale: CGFloat) -> Field? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              source.center.x.isFinite, source.center.y.isFinite else { return nil }
        let scale = max(1, min(scale.isFinite ? scale : 1, 3))
        let fullW = Int(ceil(size.width * scale)), fullH = Int(ceil(size.height * scale))
        guard fullW > 0, fullH > 0, fullW <= 4000, fullH <= 4000 else { return nil }
        // Only the neighbourhood the lamp can light: the full glass can be tall when expanded.
        let crop = CGRect(x: source.center.x - reach, y: source.center.y - reach,
                          width: reach * 2, height: reach * 2).intersection(CGRect(origin: .zero, size: size))
        guard !crop.isNull, !crop.isEmpty else { return nil }
        let x0 = max(0, Int(floor(crop.minX * scale))), y0 = max(0, Int(floor(crop.minY * scale)))
        let x1 = min(fullW, Int(ceil(crop.maxX * scale))), y1 = min(fullH, Int(ceil(crop.maxY * scale)))
        let width = x1 - x0, height = y1 - y0
        guard width > 0, height > 0 else { return nil }
        var data = [Float](repeating: 0, count: width * height * 4)
        let components = [source.color.red, source.color.green, source.color.blue]
        for row in 0..<height {
            for column in 0..<width {
                let point = CGPoint(x: (CGFloat(x0 + column) + 0.5) / scale, y: (CGFloat(y0 + row) + 0.5) / scale)
                let v = sample(at: point, size: size, radius: radius, source: source)
                guard v.alpha > 0 else { continue }
                let i = (row * width + column) * 4
                for channel in 0..<3 {
                    let color = components[channel] * (1 - v.whiteMix) + v.whiteMix
                    data[i + channel] = Float(min(1, max(0, color)) * v.alpha)
                }
                data[i + 3] = Float(v.alpha)
            }
        }
        let hue = hsv(Float(source.color.red), Float(source.color.green), Float(source.color.blue)).h
        return Field(width: width, height: height, scale: scale, data: data,
                     originX: CGFloat(x0), originY: CGFloat(y0), fullWidth: fullW, fullHeight: fullH,
                     hueX: cos(2 * .pi * hue), hueY: sin(2 * .pi * hue))
    }

    static func mix(_ fields: [(field: Field, weight: Float)]) -> CGImage? {
        mix(fields.map { MixItem(field: $0.field, weight: $0.weight) })
    }

    /// Anchor-style colour mixing. The idea is borrowed from a common aurora-glow technique
    /// (smooth-step falloff per anchor, colour layered by "mix toward this anchor", then a
    /// saturation lift); this is an original implementation. Lamps are processed from
    /// dimmest to brightest at each pixel, so every lamp's own hue survives near its
    /// centre while neighbouring lamps flow into each other instead of averaging to grey.
    /// Lamps may be offset by whole pixels to drift slowly.
    static func mix(_ items: [MixItem]) -> CGImage? {
        guard let first = items.first?.field, first.fullWidth > 0 else { return nil }
        let width = first.fullWidth, height = first.fullHeight
        guard items.allSatisfy({ $0.field.fullWidth == width && $0.field.fullHeight == height }) else { return nil }
        // Bounding box of all lamp tiles; everything outside it stays transparent.
        var minX = width, minY = height, maxX = 0, maxY = 0
        for item in items {
            let f = item.field
            minX = min(minX, Int(f.originX) + item.dx); minY = min(minY, Int(f.originY) + item.dy)
            maxX = max(maxX, Int(f.originX) + f.width + item.dx); maxY = max(maxY, Int(f.originY) + f.height + item.dy)
        }
        minX = max(0, minX); minY = max(0, minY); maxX = min(width, maxX); maxY = min(height, maxY)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard minX < maxX, minY < maxY else { return makeImage(bytes, width, height) }
        struct Layer { var w: Float; var r: Float; var g: Float; var b: Float }
        var layers = [Layer](repeating: Layer(w: 0, r: 0, g: 0, b: 0), count: items.count)
        for row in minY..<maxY {
            for column in minX..<maxX {
                var count = 0
                var transmit: Float = 1
                for item in items {
                    let sx = column - item.dx - Int(item.field.originX), sy = row - item.dy - Int(item.field.originY)
                    guard sx >= 0, sx < item.field.width, sy >= 0, sy < item.field.height else { continue }
                    let i = (sy * item.field.width + sx) * 4
                    let a = item.field.data[i + 3]
                    guard a > 0.002 else { continue }
                    let w = min(0.98, a * item.weight)
                    layers[count] = Layer(w: w,
                                          r: item.field.data[i] / a,
                                          g: item.field.data[i + 1] / a,
                                          b: item.field.data[i + 2] / a)
                    transmit *= (1 - w)
                    count += 1
                }
                guard count > 0 else { continue }
                // Continuous dominance weighting (no sorting, so no seams): each lamp's colour
                // contributes in proportion to w^p. The brighter lamp wins smoothly, a neighbour
                // flows in gradually, and equal lamps blend evenly.
                var r: Float = 0, g: Float = 0, b: Float = 0, total: Float = 0
                for index in 0..<count {
                    let layer = layers[index]
                    let k = pow(layer.w, 2.4)
                    r += layer.r * k; g += layer.g * k; b += layer.b * k; total += k
                }
                if total > 0 { r /= total; g /= total; b /= total }
                let alpha = min(0.98, 1 - transmit)
                let luma = 0.213 * r + 0.716 * g + 0.072 * b
                let lift: Float = count > 1 ? 1.22 : 1.0
                r = min(1, max(0, luma + (r - luma) * lift))
                g = min(1, max(0, luma + (g - luma) * lift))
                b = min(1, max(0, luma + (b - luma) * lift))
                let o = (row * width + column) * 4
                bytes[o] = UInt8(min(255, r * alpha * 255 + 0.5))
                bytes[o + 1] = UInt8(min(255, g * alpha * 255 + 0.5))
                bytes[o + 2] = UInt8(min(255, b * alpha * 255 + 0.5))
                bytes[o + 3] = UInt8(min(255, alpha * 255 + 0.5))
            }
        }
        return makeImage(bytes, width, height)
    }

    private static func makeImage(_ bytes: [UInt8], _ width: Int, _ height: Int) -> CGImage? {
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
