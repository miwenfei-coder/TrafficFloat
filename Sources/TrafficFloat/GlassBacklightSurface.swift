import AppKit
import SwiftUI

struct GlassLightAnchor {
    var id: String
    var bounds: Anchor<CGRect>
    var state: AgentLightState
}

struct GlassLightAnchorKey: PreferenceKey {
    static var defaultValue: [GlassLightAnchor] { [] }
    static func reduce(value: inout [GlassLightAnchor], nextValue: () -> [GlassLightAnchor]) {
        value.append(contentsOf: nextValue())
    }
}

struct GlassLamp: Equatable {
    var source: GlassLightSource
    var period: Double
    var minimumOpacity: Float
    var maximumOpacity: Float

    static func make(id: String, frame: CGRect, state: AgentLightState) -> GlassLamp? {
        let color: GlassLightRGB
        let period: Double
        let minimum: Float
        switch state {
        case .idle:
            return nil
        case .working:
            color = .init(red: 0.16, green: 0.66, blue: 0.96)
            period = 3.2; minimum = 0.68
        case .waiting:
            color = .init(red: 1.0, green: 0.68, blue: 0.22)
            period = 1.5; minimum = 0.72
        case .completed:
            color = .init(red: 0.52, green: 0.88, blue: 0.40)
            period = 2.8; minimum = 0.85
        case .error:
            color = .init(red: 1.0, green: 0.38, blue: 0.62)
            period = 1.8; minimum = 0.68
        }
        // Emitter sits exactly behind the centre of its quota ring.
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return GlassLamp(source: .init(id: id, center: center, color: color),
                         period: period, minimumOpacity: minimum, maximumOpacity: 1)
    }
}

/// Light below the crisp foreground, above the system desktop blur. Every lamp contributes its
/// cached field; the fields are ADDED in one image each tick, so neighbouring lamps genuinely mix.
/// Field maps are cached per lamp; a tick only sums them (cheap) at ~20 fps while lit.
final class GlassBacklightView: NSView {
    override var isFlipped: Bool { true }
    private var lamps: [GlassLamp] = []
    private var cornerRadius: CGFloat = 13
    private var reduceMotion = false
    private var needsUpdate = true
    private var renderedSize: CGSize = .zero
    private var renderedScale: CGFloat = 0
    private let lightLayer = CALayer()
    private let bevelLayer = CALayer()
    private var bevelKey: [CGFloat] = []
    private(set) var bevelBuildCount = 0
    private var timer: Timer?
    private struct MapKey: Equatable {
        var source: GlassLightSource
        var size: CGSize
        var radius: CGFloat
        var scale: CGFloat
    }
    private var fieldCache: [String: (key: MapKey, field: GlassLightField.Field)] = [:]
    private(set) var lightMapBuildCount = 0
    private(set) var mixRenderCount = 0
    var isTimerRunning: Bool { timer != nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(lightLayer)
        layer?.addSublayer(bevelLayer)
    }

    required init?(coder: NSCoder) { return nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    deinit { timer?.invalidate() }

    func configure(lamps: [GlassLamp], radius: CGFloat, reduceMotion: Bool) {
        guard self.lamps != lamps || cornerRadius != radius || self.reduceMotion != reduceMotion else { return }
        self.lamps = lamps
        cornerRadius = radius
        self.reduceMotion = reduceMotion
        needsUpdate = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        rebuildIfNeeded()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsUpdate = true
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTimer()
    }

    private func rebuildIfNeeded() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        guard bounds.width > 0, bounds.height > 0,
              needsUpdate || renderedSize != bounds.size || renderedScale != scale else { return }
        needsUpdate = false
        renderedSize = bounds.size
        renderedScale = scale
        let ids = Set(lamps.map { $0.source.id })
        for id in Array(fieldCache.keys) where !ids.contains(id) { fieldCache.removeValue(forKey: id) }
        for lamp in lamps {
            let key = MapKey(source: lamp.source, size: bounds.size, radius: cornerRadius, scale: scale)
            if let cached = fieldCache[lamp.source.id], cached.key == key { continue }
            if let field = GlassLightField.renderField(size: bounds.size, radius: cornerRadius,
                                                      source: lamp.source, scale: scale) {
                fieldCache[lamp.source.id] = (key, field)
                lightMapBuildCount += 1
            } else {
                fieldCache.removeValue(forKey: lamp.source.id)
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lightLayer.frame = bounds
        lightLayer.contentsScale = scale
        bevelLayer.frame = bounds
        bevelLayer.contentsScale = scale
        let key: [CGFloat] = [bounds.width, bounds.height, cornerRadius, scale]
        if key != bevelKey {
            bevelKey = key
            bevelLayer.contents = GlassBevel.render(size: bounds.size, radius: cornerRadius, scale: scale)
            bevelBuildCount += 1
        }
        CATransaction.commit()
        tick()
        updateTimer()
    }

    private func updateTimer() {
        let shouldRun = !lamps.isEmpty && !reduceMotion && window != nil
        if shouldRun, timer == nil {
            let t = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if !shouldRun, let t = timer {
            t.invalidate()
            timer = nil
        }
    }

    static func weight(for lamp: GlassLamp, at time: Double, reduceMotion: Bool) -> Float {
        if reduceMotion { return 0.95 }
        let phase = (time.truncatingRemainder(dividingBy: lamp.period)) / lamp.period
        let wave = Float(0.5 - 0.5 * cos(2 * Double.pi * phase))
        return lamp.minimumOpacity + (lamp.maximumOpacity - lamp.minimumOpacity) * wave
    }

    private static func phase(of id: String) -> Double {
        Double(id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 997 }) / 997 * 2 * .pi
    }

    /// Sums the cached lamp fields at `time`. Lamps drift very slowly so neighbouring light
    /// flows into itself instead of sitting as fixed bands. Internal for the standalone check.
    @discardableResult
    func tick(at time: Double = CACurrentMediaTime()) -> CGImage? {
        let items = lamps.compactMap { lamp -> GlassLightField.MixItem? in
            guard let cached = fieldCache[lamp.source.id] else { return nil }
            let item = GlassLightField.MixItem(
                field: cached.field,
                weight: Self.weight(for: lamp, at: time, reduceMotion: reduceMotion))
            // No positional drift: shifting the field would detach the edge light from the real glass edge.
            return item
        }
        let image = GlassLightField.mix(items)
        mixRenderCount += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lightLayer.contents = image
        CATransaction.commit()
        return image
    }
}

struct GlassBacklightSurface: NSViewRepresentable {
    var lamps: [GlassLamp]
    var radius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> GlassBacklightView {
        let view = GlassBacklightView(frame: .zero)
        view.configure(lamps: lamps, radius: radius, reduceMotion: reduceMotion)
        return view
    }

    func updateNSView(_ nsView: GlassBacklightView, context: Context) {
        nsView.configure(lamps: lamps, radius: radius, reduceMotion: reduceMotion)
    }
}
