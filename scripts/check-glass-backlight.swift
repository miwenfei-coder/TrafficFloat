// Standalone check. Compile with GlassLightField.swift, GlassBacklightSurface.swift,
// and WindowFrostSurface.swift. This stub supplies state names only, not monitor behavior.
import AppKit
import SwiftUI

enum AgentLightState: CaseIterable { case idle, working, waiting, completed, error }

@main
@MainActor
struct GlassBacklightCheck {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let size = CGSize(width: 248, height: 34)
        let source = GlassLightSource(id: "F", center: CGPoint(x: 57, y: 21),
                                      color: .init(red: 0.12, green: 0.49, blue: 1))
        func value(_ x: CGFloat, _ y: CGFloat, _ src: GlassLightSource? = nil) -> GlassLightSample {
            GlassLightField.sample(at: CGPoint(x: x, y: y), size: size, radius: 13,
                                   source: src ?? source)
        }
        precondition(value(57, 21).body > value(72, 21).body, "Emitter must diffuse away")
        precondition(value(72, 21).body > value(105, 21).body, "Halo must fall off with distance")
        precondition(value(57, 33).rim > value(57, 23).rim, "Light must gather near the glass edge")
        precondition(value(57, 33).rim > value(135, 33).rim * 10, "No uniformly bright outline")
        precondition(value(0, 0).alpha == 0, "Rounded corner must be clear")
        precondition(value(230, 20).alpha == 0, "Far edge must remain unlit")
        var moved = source
        moved.center.x = 125
        precondition(value(125, 33, moved).rim > value(57, 33, moved).rim * 5,
                     "Moving the lamp must move its edge response")
        for y in stride(from: CGFloat(0.5), through: 33.5, by: 1) {
            for x in stride(from: CGFloat(0.5), through: 247.5, by: 1) {
                let sample = value(x, y)
                precondition(sample.alpha.isFinite && (0...1).contains(sample.alpha))
            }
        }
        let bitmap = GlassLightField.render(size: size, radius: 13, source: source, scale: 2)!
        precondition(bitmap.rect.maxX <= size.width && bitmap.rect.maxY <= size.height)
        let data = bitmap.image.dataProvider!.data! as Data
        for index in stride(from: 0, to: data.count, by: 4) {
            precondition(data[index] <= data[index + 3]
                         && data[index + 1] <= data[index + 3]
                         && data[index + 2] <= data[index + 3], "Must use premultiplied alpha")
        }
        precondition(GlassLightField.render(size: .zero, radius: 13, source: source, scale: 2) == nil)
        let frame = CGRect(x: 45, y: 5, width: 24, height: 24)
        precondition(GlassLamp.make(id: "F", frame: frame, state: .idle) == nil, "Idle must not draw a dot")
        let working = GlassLamp.make(id: "F", frame: frame, state: .working)!
        let view = GlassBacklightView(frame: CGRect(origin: .zero, size: size))
        view.configure(lamps: [working], radius: 13, reduceMotion: false)
        view.layout()
        let initialBuilds = view.lightMapBuildCount
        precondition(initialBuilds == 1)
        precondition(view.hitTest(.zero) == nil, "Background must pass clicks through")
        // Mixing again must not recompute lamp fields.
        for i in 0..<50 { view.tick(at: Double(i) * 0.05) }
        precondition(view.lightMapBuildCount == initialBuilds, "Ticks must reuse cached fields")
        for _ in 0..<100 {
            view.configure(lamps: [working], radius: 13, reduceMotion: false)
            view.layout()
        }
        precondition(view.lightMapBuildCount == initialBuilds, "Unchanged UI updates must reuse fields")
        view.frame.size = CGSize(width: 320, height: 300)
        view.layout()
        precondition(view.lightMapBuildCount == initialBuilds + 1, "Resize must refresh edge geometry")
        let error = GlassLamp.make(id: "F", frame: frame, state: .error)!
        let beforeMotionChange = view.lightMapBuildCount
        view.configure(lamps: [error], radius: 16, reduceMotion: true)
        view.layout()
        precondition(view.lightMapBuildCount == beforeMotionChange + 1, "Changed colour/radius rebuilds one field")
        precondition(!view.isTimerRunning, "Reduce Motion must stop the animation timer")
        let reduced = view.lightMapBuildCount
        view.configure(lamps: [error], radius: 16, reduceMotion: false)
        view.layout()
        precondition(view.lightMapBuildCount == reduced, "Motion settings must not rebuild fields")
        let second = GlassLamp.make(id: "O", frame: frame.offsetBy(dx: 30, dy: 0), state: .completed)!
        view.configure(lamps: [error, second], radius: 16, reduceMotion: true)
        view.layout()
        precondition(view.lightMapBuildCount == reduced + 1, "Only build the new lamp")
        view.configure(lamps: [], radius: 16, reduceMotion: true)
        view.layout()
        precondition(!view.isTimerRunning, "Idle must stop the timer")

        // Additive mixing: two overlapping lamps must brighten and blend colour.
        let mixSize = CGSize(width: 120, height: 60)
        let blue = GlassLightSource(id: "B", center: CGPoint(x: 50, y: 30), color: .init(red: 0.16, green: 0.66, blue: 0.96))
        let orange = GlassLightSource(id: "O", center: CGPoint(x: 70, y: 30), color: .init(red: 1.0, green: 0.68, blue: 0.22))
        let fb = GlassLightField.renderField(size: mixSize, radius: 20, source: blue, scale: 1)!
        let fo = GlassLightField.renderField(size: mixSize, radius: 20, source: orange, scale: 1)!
        let both = GlassLightField.mix([(fb, 1), (fo, 1)])!
        let onlyBlue = GlassLightField.mix([(fb, 1)])!
        func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: Double, g: Double, b: Double, a: Double) {
            let d = image.dataProvider!.data! as Data
            let i = (y * image.width + x) * 4
            let a = max(0.0001, Double(d[i + 3]) / 255)
            return (Double(d[i]) / 255 / a, Double(d[i + 1]) / 255 / a, Double(d[i + 2]) / 255 / a, a)
        }
        let mid = pixel(both, 60, 30), solo = pixel(onlyBlue, 60, 30)
        precondition(mid.a > solo.a, "Overlap must be brighter than one lamp")
        precondition(mid.r > solo.r + 0.05 && mid.b < solo.b, "Overlap must pick up the other colour")
        let farLeft = pixel(both, 40, 30), farRight = pixel(both, 80, 30)
        precondition(farLeft.b > farLeft.r && farRight.r > farRight.b, "Each lamp keeps its own hue near its centre")
        precondition(GlassLightField.mix([(fb, 1), (GlassLightField.renderField(size: CGSize(width: 50, height: 50), radius: 10, source: blue, scale: 1)!, 1)]) == nil,
                     "Mismatched fields are rejected")

        // Regression: the expanded glass is tall; the lamp must still render (it once vanished).
        let tall = CGSize(width: 332, height: 620)
        let tallLamp = GlassLamp.make(id: "F", frame: CGRect(x: 45, y: 5, width: 24, height: 24), state: .working)!
        let tallView = GlassBacklightView(frame: CGRect(origin: .zero, size: tall))
        tallView.configure(lamps: [tallLamp], radius: 24, reduceMotion: true)
        tallView.layout()
        precondition(tallView.lightMapBuildCount == 1, "Lamp must render on the expanded (tall) glass")
        let tallImage = tallView.tick(at: 0)
        precondition(tallImage != nil && tallImage!.height >= Int(tall.height), "Expanded glass must get a light image")
        let tallData = tallImage!.dataProvider!.data! as Data
        let lampPixel = (Int(17 * 2) * tallImage!.width + Int(57 * 2)) * 4
        precondition(tallData[lampPixel + 3] > 40, "Lamp must be visibly lit after expanding")

        // Exercise the actual anchor-preference -> native-view composition offscreen.
        let host = NSHostingView(rootView: AnchorCheckView())
        host.safeAreaRegions = []
        let window = NSPanel(contentRect: CGRect(origin: CGPoint(x: 100_000, y: 100_000), size: size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        func findLights(_ root: NSView) -> [GlassBacklightView] {
            (root as? GlassBacklightView).map { [$0] } ?? root.subviews.flatMap(findLights)
        }
        let anchored = findLights(host)
        precondition(anchored.count == 1 && anchored[0].lightMapBuildCount == 1,
                     "Anchored lamp must reach the native background")
        precondition(anchored[0].frame.size == size, "Light surface must fill the glass")
        window.orderOut(nil)
        window.close()

        if CommandLine.arguments.count > 1 {
            // Isolated light-map illustration, NOT a desktop screenshot or UI acceptance.
            let representation = NSBitmapImageRep(cgImage: bitmap.image)
            try representation.representation(using: .png, properties: [:])!
                .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        print("PASS: scattering/rim coupling, falloff, clipping, cached fields, resize, Reduce Motion, idle stop,")
        print("      click passthrough, anchor composition, and additive colour mixing of overlapping lamps.")
        print("Visual desktop blur and actual mouse press/drag still require user acceptance.")
    }
}

private struct AnchorCheckView: View {
    var body: some View {
        Color.clear.frame(width: 24, height: 24)
            .anchorPreference(key: GlassLightAnchorKey.self, value: .bounds) {
                [GlassLightAnchor(id: "F", bounds: $0, state: .working)]
            }
            .frame(width: 248, height: 34)
            .backgroundPreferenceValue(GlassLightAnchorKey.self) { anchors in
                GeometryReader { proxy in
                    WindowFrostSurface().overlay {
                        GlassBacklightSurface(lamps: anchors.compactMap {
                            GlassLamp.make(id: $0.id, frame: proxy[$0.bounds], state: $0.state)
                        }, radius: 13)
                    }
                }
            }
    }
}
