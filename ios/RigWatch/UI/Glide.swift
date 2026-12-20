import QuartzCore
import SwiftUI

/// Colour and ring position that glide to each new sample.
///
/// These are Core Animation layers on purpose. Samples come every second, so something is always moving: animated by
/// SwiftUI, twelve tiles redraw on every frame and cost the app about a third of a core. Here the app hands over the new
/// value once a second and the system's render server does the rest.
private enum Glide {
    static let duration = 0.8

    /// Moves `layer.key` to `value` from wherever it is on screen right now.
    @MainActor static func move(_ layer: CALayer, _ key: String, to value: Any, animated: Bool) {
        if animated {
            let a = CABasicAnimation(keyPath: key)
            a.fromValue = (layer.presentation() ?? layer).value(forKeyPath: key)
            a.toValue = value
            a.duration = duration
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(a, forKey: key)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.setValue(value, forKeyPath: key)
        CATransaction.commit()
    }
}

/// A filled rectangle (rounded if asked) whose colour glides. Mask it with text to get gliding text.
struct GlideColor: View {
    let color: Color
    var cornerRadius: CGFloat = 0
    @Environment(\.self) private var environment

    var body: some View {
        GlideRepresentable(color: color.resolve(in: environment).cgColor, cornerRadius: cornerRadius)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A ring's filled arc, clockwise from the top.
struct GlideArc: View {
    let fraction: Double? // 0–1
    let color: Color
    let lineWidth: CGFloat
    @Environment(\.self) private var environment

    var body: some View {
        GlideRepresentable(color: color.resolve(in: environment).cgColor, arc: .init(fraction: fraction, lineWidth: lineWidth),
                           scale: environment.displayScale)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct ArcSpec: Equatable {
    var fraction: Double?
    var lineWidth: CGFloat
}

#if os(macOS)
private typealias PlatformView = NSView
private typealias PlatformRepresentable = NSViewRepresentable
#else
private typealias PlatformView = UIView
private typealias PlatformRepresentable = UIViewRepresentable
#endif

private struct GlideRepresentable: PlatformRepresentable {
    let color: CGColor
    var cornerRadius: CGFloat = 0
    var arc: ArcSpec?
    var scale: CGFloat = 2

    #if os(macOS)
    func makeNSView(context: Context) -> GlideLayerView { GlideLayerView() }
    func updateNSView(_ view: GlideLayerView, context: Context) { view.show(self) }
    #else
    func makeUIView(context: Context) -> GlideLayerView { GlideLayerView() }
    func updateUIView(_ view: GlideLayerView, context: Context) { view.show(self) }
    #endif
}

private final class GlideLayerView: PlatformView {
    private let shape = CAShapeLayer()
    private var shown: GlideRepresentable?

    override init(frame: CGRect) {
        super.init(frame: frame)
        #if os(macOS)
        wantsLayer = true
        layer?.addSublayer(shape)
        #else
        isUserInteractionEnabled = false
        layer.addSublayer(shape)
        #endif
        shape.fillColor = nil
        shape.lineCap = .round
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ new: GlideRepresentable) {
        let old = shown
        shown = new
        let animated = old != nil // the first value just appears
        if let arc = new.arc {
            if old?.arc?.lineWidth != arc.lineWidth || old?.scale != new.scale {
                shape.lineWidth = arc.lineWidth
                shape.contentsScale = new.scale
                place()
            }
            shape.isHidden = (arc.fraction ?? 0) <= 0
            let end = min(1, max(0, arc.fraction ?? 0))
            if old?.arc?.fraction != arc.fraction { Glide.move(shape, "strokeEnd", to: end, animated: animated) }
            if old?.color != new.color { Glide.move(shape, "strokeColor", to: new.color, animated: animated) }
        } else {
            shape.cornerRadius = new.cornerRadius
            shape.cornerCurve = .continuous
            if old?.color != new.color { Glide.move(shape, "backgroundColor", to: new.color, animated: animated) }
        }
    }

    /// Fits the layer to the view, without animating a resize.
    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        if let arc = shown?.arc {
            let radius = max(0, min(bounds.width, bounds.height) / 2 - arc.lineWidth / 2)
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            let path = CGMutablePath()
            #if os(macOS) // y points up
            path.addArc(center: center, radius: radius, startAngle: .pi / 2, endAngle: -1.5 * .pi, clockwise: true)
            #else
            path.addArc(center: center, radius: radius, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: false)
            #endif
            shape.path = path
        }
        CATransaction.commit()
    }

    #if os(macOS)
    override func layout() { super.layout(); place() }
    #else
    override func layoutSubviews() { super.layoutSubviews(); place() }
    #endif
}
