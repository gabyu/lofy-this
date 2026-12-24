import SwiftUI

/// Framed panel with a small label and a live value, used by the graph row.
struct Panel<Content: View>: View {
    @EnvironmentObject var themes: ThemeStore
    let title: String
    var value: String = ""
    @ViewBuilder var content: Content

    var body: some View {
        let th = themes.theme
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(th.label(title)).font(th.font(9)).foregroundColor(th.dim).lineLimit(1)
                Spacer()
                Text(value).font(th.font(10)).monospacedDigit().foregroundColor(th.accent).lineLimit(1).fixedSize()
            }
            content
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(Rectangle().stroke(th.border, lineWidth: 1))
    }
}

/// Sits behind the content: any click on a part of the window that is not a control drags the window.
/// (isMovableByWindowBackground alone does not work: the SwiftUI hosting view takes the mouse-down.)
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct QuitButton: View {
    @EnvironmentObject var themes: ThemeStore
    var body: some View {
        let th = themes.theme
        Button { NSApp.terminate(nil) } label: {
            Text("✕").font(th.font(11, .bold)).foregroundColor(th.dim)
                .frame(width: 20, height: 20)
                .overlay(Rectangle().stroke(th.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help("Quit")
    }
}

struct OutlineButton: View {
    @EnvironmentObject var themes: ThemeStore
    let title: String
    var color: Color? = nil
    var filled = false
    let action: () -> Void

    var body: some View {
        let th = themes.theme
        let c = color ?? th.accent
        Button(action: action) {
            Text(th.label(title)).font(th.font(11, .medium))
                .foregroundColor(filled ? th.bg : c)
                .padding(.horizontal, 10).frame(height: 20)
                .background(filled ? c : Color.clear)
                .overlay(Rectangle().stroke(c, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }
}

/// Scrolling step graph. New samples slide in smoothly between the (about 2 per second) progress ticks.
/// Time-based, drawn with the display (60/120 Hz) while encoding.
struct Sparkline: View {
    @EnvironmentObject var themes: ThemeStore
    let values: [Double]
    let minV: Double
    let maxV: Double
    var ref: Double? = nil            // reference line (cap, target)
    let lastAt: Date
    let active: Bool
    var tick: Double = 0.5            // expected seconds between samples
    private let n = 60

    var body: some View {
        let th = themes.theme
        TimelineView(.animation(minimumInterval: 1.0 / 10, paused: !active)) { tl in
            Canvas { ctx, size in
                let w = size.width, h = size.height
                func y(_ v: Double) -> CGFloat {
                    let f = (v - minV) / max(maxV - minV, 0.0001)
                    return h - CGFloat(min(1, max(0, f))) * h
                }
                for g in [h / 3, 2 * h / 3] {
                    var p = Path(); p.move(to: CGPoint(x: 0, y: g)); p.addLine(to: CGPoint(x: w, y: g))
                    ctx.stroke(p, with: .color(th.border), lineWidth: 1)
                }
                if let r = ref {
                    var p = Path(); p.move(to: CGPoint(x: 0, y: y(r))); p.addLine(to: CGPoint(x: w, y: y(r)))
                    ctx.stroke(p, with: .color(th.accent2.opacity(0.55)), lineWidth: 1)
                }
                let vs = Array(values.suffix(n))
                guard vs.count > 1 else { return }
                let dx = w / CGFloat(n - 1)
                let frac = active ? CGFloat(min(1, tl.date.timeIntervalSince(lastAt) / tick)) : 0
                let offset = n - vs.count
                // Smooth line (anti-aliased), not a staircase: quadratic curves through segment midpoints.
                // The curve stays inside the range of the data (no overshoot), so it never shows a value that was not measured.
                let pts: [CGPoint] = vs.enumerated().map {
                    CGPoint(x: CGFloat($0.offset + offset) * dx - frac * dx, y: y($0.element))
                }
                var line = Path()
                line.move(to: pts[0])
                for i in 1..<pts.count {
                    let mid = CGPoint(x: (pts[i - 1].x + pts[i].x) / 2, y: (pts[i - 1].y + pts[i].y) / 2)
                    line.addQuadCurve(to: mid, control: pts[i - 1])
                }
                line.addLine(to: pts[pts.count - 1])
                var area = line
                area.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: h))
                area.addLine(to: CGPoint(x: pts[0].x, y: h))
                area.closeSubpath()
                ctx.clip(to: Path(CGRect(origin: .zero, size: size)))
                ctx.fill(area, with: .color(th.accent.opacity(0.5)))     // flat half colour, no outline
            }
        }
    }
}

/// One segmented meter per core. A new measurement arrives once a second; segments then light up or go out one by one
/// over that second, always whole. Core Animation does the steps (redrawing frame by frame here cost about ten times more).
struct CoreBars: View {
    @EnvironmentObject var themes: ThemeStore
    let cores: [Double]
    var body: some View {
        CoreMeters(cores: cores, lit: NSColor(themes.theme.accent).cgColor, unlit: NSColor(themes.theme.cellTodo).cgColor)
    }
}

private struct CoreMeters: NSViewRepresentable {
    let cores: [Double]
    let lit: CGColor, unlit: CGColor
    func makeNSView(context: Context) -> CoreMetersView { CoreMetersView() }
    func updateNSView(_ v: CoreMetersView, context: Context) { v.show(cores, lit: lit, unlit: unlit) }
}

private final class CoreMetersView: NSView {
    private let segs = 20
    private var columns: [(off: CAShapeLayer, on: CAShapeLayer, mask: CALayer)] = []
    private var values: [Double] = []

    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }      // clicks fall through: the window stays draggable

    func show(_ new: [Double], lit: CGColor, unlit: CGColor) {
        if columns.count != new.count { rebuild(new.count) }
        let changed = new != values
        values = new
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for c in columns { c.off.fillColor = unlit; c.on.fillColor = lit }
        CATransaction.commit()
        if changed { apply(animated: true) }
    }

    private func rebuild(_ count: Int) {
        columns.forEach { $0.off.removeFromSuperlayer(); $0.on.removeFromSuperlayer() }
        columns = (0..<count).map { _ in
            let off = CAShapeLayer(), on = CAShapeLayer(), mask = CALayer()
            mask.backgroundColor = .black
            mask.anchorPoint = .zero
            on.mask = mask
            layer?.addSublayer(off); layer?.addSublayer(on)
            return (off, on, mask)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard !columns.isEmpty else { return }
        let gapX: CGFloat = 3
        let w = (bounds.width - CGFloat(columns.count - 1) * gapX) / CGFloat(columns.count)
        let h = (bounds.height - CGFloat(segs - 1)) / CGFloat(segs)
        let path = CGMutablePath()
        for i in 0..<segs { path.addRect(CGRect(x: 0, y: CGFloat(i) * (h + 1), width: w, height: h)) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (n, c) in columns.enumerated() {
            let frame = CGRect(x: CGFloat(n) * (w + gapX), y: 0, width: w, height: bounds.height)
            c.off.frame = frame; c.on.frame = frame
            c.off.path = path; c.on.path = path
            c.mask.position = .zero
        }
        CATransaction.commit()
        apply(animated: false)
    }

    /// Height that ends exactly on the top of the n-th segment: a segment is either lit or not, never partly.
    private func height(_ n: Int) -> CGFloat {
        let h = (bounds.height - CGFloat(segs - 1)) / CGFloat(segs)
        return CGFloat(n) * (h + 1) - 0.5
    }

    private func apply(animated: Bool) {
        for (c, v) in zip(columns, values) {
            let count = min(segs, max(1, Int((v * Double(segs)).rounded())))     // an idle core keeps one block
            let shownHeight = c.mask.presentation()?.bounds.height ?? c.mask.bounds.height
            let h = (bounds.height - CGFloat(segs - 1)) / CGFloat(segs)
            let previous = min(segs, max(1, Int(((shownHeight + 0.5) / (h + 1)).rounded())))
            let width = c.on.bounds.width
            CATransaction.begin(); CATransaction.setDisableActions(true)
            c.mask.bounds = CGRect(x: 0, y: 0, width: width, height: height(count))
            CATransaction.commit()
            c.mask.removeAnimation(forKey: "steps")
            guard animated, previous != count else { continue }
            // one whole segment after the other, spread over the second
            let path = Array(stride(from: previous, through: count, by: count > previous ? 1 : -1))
            let a = CAKeyframeAnimation(keyPath: "bounds")
            a.calculationMode = .discrete
            a.values = path.map { NSValue(rect: NSRect(x: 0, y: 0, width: width, height: height($0))) }
            a.keyTimes = (0...path.count).map { NSNumber(value: Double($0) / Double(path.count)) }
            a.duration = 1
            c.mask.add(a, forKey: "steps")
        }
    }
}

// MARK: themed scroll view

private struct ScrollMetrics: PreferenceKey {
    struct Value: Equatable { var offset: CGFloat = 0; var height: CGFloat = 1 }
    static var defaultValue = Value()
    static func reduce(value: inout Value, nextValue: () -> Value) { value = nextValue() }
}

/// ScrollView without the system scroller: a thin indicator drawn from the theme (colour, width).
/// Scrolling by wheel or trackpad works as usual; the indicator is display only.
struct ThemedScrollView<Content: View>: View {
    @EnvironmentObject var themes: ThemeStore
    @ViewBuilder var content: Content
    @State private var metrics = ScrollMetrics.Value()

    var body: some View {
        let th = themes.theme
        GeometryReader { outer in
            ScrollView(.vertical, showsIndicators: false) {
                content.background(
                    GeometryReader { g in
                        Color.clear.preference(key: ScrollMetrics.self,
                                               value: .init(offset: -g.frame(in: .named("themedScroll")).minY, height: g.size.height))
                    })
            }
            .coordinateSpace(name: "themedScroll")
            .onPreferenceChange(ScrollMetrics.self) { metrics = $0 }
            .overlay(alignment: .topTrailing) {
                let viewH = outer.size.height
                if metrics.height > viewH + 1 {
                    let thumbH = max(18, viewH * viewH / metrics.height)
                    let travel = max(1, metrics.height - viewH)
                    let frac = min(1, max(0, metrics.offset / travel))
                    Rectangle()
                        .fill(th.scrollThumb)
                        .frame(width: th.scrollWidth, height: thumbH)
                        .offset(y: frac * (viewH - thumbH))
                        .padding(.trailing, 1)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

/// The app's own icon, so the title bar and the Dock show exactly the same drawing.
/// (An app icon image carries a transparent border of about 10% per side, hence the frame larger than the mark.)
struct AppMark: View {
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 26, height: 26).frame(height: 20)
    }
}

struct Brand: View {
    @EnvironmentObject var themes: ThemeStore
    var body: some View {
        let th = themes.theme
        HStack(spacing: 8) {
            AppMark()
            Text("LOFY This").font(th.font(14, .bold)).foregroundColor(th.accent)
        }
    }
}
