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
                Text(th.label(title)).font(th.font(9)).foregroundColor(th.dim)
                Spacer()
                Text(value).font(th.font(10)).foregroundColor(th.accent)
            }
            content
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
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
    var ref: Double? = nil            // dashed reference line (cap, target)
    let lastAt: Date
    let active: Bool
    var tick: Double = 0.5            // expected seconds between samples
    private let n = 60

    var body: some View {
        let th = themes.theme
        TimelineView(.animation(minimumInterval: nil, paused: !active)) { tl in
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
                    ctx.stroke(p, with: .color(th.accent2), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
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
                ctx.fill(area, with: .linearGradient(Gradient(colors: [th.accent.opacity(0.28), th.accent.opacity(0.02)]),
                                                     startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: h)))
                ctx.stroke(line, with: .color(th.accent),
                           style: StrokeStyle(lineWidth: th.lineWidth, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

struct CoreBars: View {
    @EnvironmentObject var themes: ThemeStore
    let cores: [Double]

    var body: some View {
        let th = themes.theme
        GeometryReader { geo in
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(cores.enumerated()), id: \.offset) { _, v in
                    // minimum 2 px so an idle core is still visible as a bar (the height above that is the real load)
                    Rectangle().fill(v > 0.6 ? th.accent : th.cellDone)
                        .frame(height: max(2, geo.size.height * CGFloat(v)))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .animation(.linear(duration: 0.45), value: cores)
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
                    RoundedRectangle(cornerRadius: th.scrollWidth / 2)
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
