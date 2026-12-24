import SwiftUI
import LofyEngine

/// Console screen. Vertical budget: header 20 | graphs 124 | block panel 144 | bottom row = rest.
struct ConsoleScreen: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 8) {
            HeaderBar()
            GraphRow().frame(height: 124)
            BlockPanel().frame(height: 144)
            BottomRow().frame(maxHeight: .infinity)
        }.padding(12)
    }
}

struct HeaderBar: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    var body: some View {
        let th = themes.theme
        HStack(spacing: 12) {
            Brand()
            Spacer()
            Text(subtitle).font(th.font(11)).foregroundColor(th.dim).lineLimit(1)
            Spacer()
            right
            QuitButton()
        }.frame(height: 20)
    }

    var subtitle: String {
        guard let p = model.probe, let plan = model.plan else { return "" }
        let name = URL(fileURLWithPath: p.path).lastPathComponent
        return "\(name) → \(plan.options.format.label) | < \(String(format: "%.1f", Double(plan.targetBytes) / 1e9)) GB"
    }

    @ViewBuilder var right: some View {
        let th = themes.theme
        switch model.stage {
        case .encoding:
            Text(String(format: "%.1f%% | ETA %@ | ×%.2f", model.pct, model.etaText, model.speed)).font(th.font(11)).foregroundColor(th.accent)
            OutlineButton(title: "cancel ■", color: th.warn) { model.cancel() }
        case .done:
            Text(model.resultText).font(th.font(11)).foregroundColor(th.accent)
            if model.overTarget { OutlineButton(title: "retry tighter ↻", color: th.warn) { model.retryTighter() } }
            OutlineButton(title: "reveal") { model.reveal() }
            OutlineButton(title: "new", color: th.dim) { model.reset() }
        default:
            TracksButton()
            OutlineButton(title: "change format", color: th.dim) {
                if let p = model.probe, !p.isMP4Family { model.stage = .pickFormat } else { model.reset() }
            }
            if model.scanning {
                OutlineButton(title: "reading source…", color: th.dim) {}
            } else {
                OutlineButton(title: "start ▶", filled: true) { model.start() }
            }
        }
    }
}

/// Audio and subtitle tracks to keep. Everything is ticked by default.
struct TracksButton: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    @State private var open = false

    var body: some View {
        if let p = model.probe, p.audio.count + p.subtitles.count > 0 {
            let total = p.audio.count + p.subtitles.count
            let mp4 = model.format == .h264
            let kept = p.audio.filter { !model.dropped.contains($0.index) }.count
                + p.subtitles.filter { !model.dropped.contains($0.index) && !(mp4 && $0.isImage) }.count
            OutlineButton(title: "tracks \(kept)/\(total)", color: themes.theme.dim) { open.toggle() }
                .popover(isPresented: $open, arrowEdge: .bottom) { list(p, mp4: mp4) }
        }
    }

    private func list(_ p: ProbeResult, mp4: Bool) -> some View {
        let th = themes.theme
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(p.audio, id: \.index) { a in
                    row(a.index, "audio", "\(a.language ?? "?") | \(a.codec) | \(a.channels) ch", locked: false)
                }
                ForEach(p.subtitles, id: \.index) { s in
                    let blocked = mp4 && s.isImage
                    row(s.index, "subs", "\(s.language ?? "?") | \(s.codec)" + (blocked ? " | image, not possible in MP4" : ""), locked: blocked)
                }
                if !p.audio.isEmpty && p.audio.allSatisfy({ model.dropped.contains($0.index) }) {
                    Text("no audio: the output will be silent").font(th.font(10)).foregroundColor(th.warn)
                }
            }.padding(12)
        }
        .frame(width: 330, height: min(300, CGFloat(p.audio.count + p.subtitles.count) * 23 + 44))
        .background(th.bg)
    }

    private func row(_ index: Int, _ kind: String, _ detail: String, locked: Bool) -> some View {
        let th = themes.theme
        let on = !locked && !model.dropped.contains(index)
        return Button { model.toggleTrack(index) } label: {
            HStack(spacing: 8) {
                Text(on ? "■" : "□").foregroundColor(on ? th.accent : th.dim)
                Text(th.label(kind)).foregroundColor(th.dim).frame(width: 40, alignment: .leading)
                Text(detail).foregroundColor(on ? th.text : th.dim).lineLimit(1)
                Spacer()
            }.font(th.font(11)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusEffectDisabled().disabled(locked)
    }
}

struct GraphRow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    var body: some View {
        let th = themes.theme
        let plan = model.plan
        let cap = plan?.videoKbps ?? 2000
        let targetGB = Double(plan?.targetBytes ?? 2_000_000_000) / 1e9
        let src = Double(model.probe?.sizeBytes ?? 0)
        let proj = model.projectedGB.last ?? 0
        let srcKbps = src > 0 ? src * 8 / 1000 / max(1, model.probe?.durationSeconds ?? 1) : 5000
        HStack(spacing: 8) {
            Panel(title: "fps", value: model.fps.last.map { String(format: "%.1f", $0) } ?? "–") {
                Sparkline(values: model.fps, minV: 0, maxV: max(60, (model.fps.max() ?? 0) * 1.15),
                          lastAt: model.lastSampleAt, active: model.isEncoding)
            }
            Panel(title: "bitrate / cap", value: "\(mbps(model.bitrate.last)) / \(mbps(cap)) Mb/s") {
                // Scale from the source bitrate when the cap is far above it (short clips): otherwise the graph is flat.
                Sparkline(values: model.bitrate, minV: 0, maxV: max(min(cap, srcKbps * 1.5) * 1.3, (model.bitrate.max() ?? 0) * 1.1),
                          ref: cap, lastAt: model.lastSampleAt, active: model.isEncoding)
            }
            Panel(title: "size proj", value: proj > 0 ? String(format: "%.2f GB", proj) : "–") {
                VStack(alignment: .leading, spacing: 3) {
                    Sparkline(values: model.projectedGB, minV: 0, maxV: max(targetGB * 1.3, (model.projectedGB.max() ?? 0) * 1.1),
                              ref: targetGB, lastAt: model.lastSampleAt, active: model.isEncoding)
                    Text(th.label(ratioText(src: src, proj: proj))).font(th.font(10)).foregroundColor(th.dim).lineLimit(1)
                }
            }
            Panel(title: "cpu", value: String(format: "%.0f%%", (model.cores.reduce(0, +) / Double(max(1, model.cores.count))) * 100)) {
                CoreBars(cores: model.cores)
            }
            LevelPanel().frame(width: 92)
            ThermalPanel().frame(width: 84)
        }
    }

    /// Short form so the value never wraps: one decimal below 100 Mb/s, none above.
    func mbps(_ kbps: Double?) -> String {
        guard let k = kbps else { return "–" }
        return String(format: k < 100_000 ? "%.1f" : "%.0f", k / 1000)
    }

    func ratioText(src: Double, proj: Double) -> String {
        guard proj > 0, src > 0 else { return "ratio –" }
        return String(format: "ratio %.1f:1 | saves ~%.1f GB", src / (proj * 1e9), (src - proj * 1e9) / 1e9)
    }
}

struct BlockPanel: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    @State private var hover: Int? = nil
    private let cols = 108, rows = 4, cellH: CGFloat = 12, gap: CGFloat = 1

    var body: some View {
        let th = themes.theme
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(th.label(model.sourceSlice.isEmpty ? (model.scanning ? "output weight per slice | reading source..." : "output weight per slice") : "output weight per slice | faint = estimate")).font(th.font(9)).foregroundColor(th.dim)
                Spacer()
                Text(th.label(readout)).font(th.font(10)).foregroundColor(th.text)
            }.frame(height: 14)
            Curve().frame(maxHeight: .infinity)
            Grid().frame(height: CGFloat(rows) * cellH + CGFloat(rows - 1) * gap)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .overlay(Rectangle().stroke(th.border, lineWidth: 1))
    }

    var readout: String {
        let i = hover ?? model.doneSlice
        let s = model.sliceSeconds
        let range = "\(Format.clock(Double(i) * s))–\(Format.clock(Double(i + 1) * s))"
        let tag: String
        if !model.isEncoding && model.outSeconds == 0 { return "#\(i + 1) | \(range) | not encoded yet" }
        if i < model.doneSlice { tag = "encoded" } else if i == model.doneSlice && model.isEncoding { tag = "encoding" } else { tag = "not encoded yet" }
        let mb = model.sliceOut[i] / 1e6
        let who = hover != nil ? "hover" : "now"
        let est = model.sliceEstimate
        if est.count == AppModel.sliceCount, i >= model.doneSlice || model.outSeconds == 0 {
            return String(format: "%@ | %@ | #%d | %@ | source %.1f MB | est. output ~%.1f MB", who, tag, i + 1, range, model.sourceSlice[i] / 1e6, est[i] / 1e6)
        }
        return String(format: "%@ | %@ | #%d | %@ | output %.1f MB", who, tag, i + 1, range, mb)
    }

    /// One bar per grid column (mean of its 4 slices), so bars and cells line up.
    /// Solid: measured output. Faint: estimate (source weight x ratio) for what is not encoded yet.
    func Curve() -> some View {
        let th = themes.theme
        return Canvas { ctx, size in
            let done = model.doneSlice
            let finished = model.pct >= 100
            let started = model.outSeconds > 0
            let out = model.sliceOut
            let est = model.sliceEstimate
            let hasEst = est.count == AppModel.sliceCount
            var bars: [(value: Double, color: Color)] = []
            for col in 0..<cols {
                let slices = (col * rows)..<((col + 1) * rows)
                let encoded = finished || (started && slices.upperBound <= done)
                let current = !encoded && started && slices.contains(done)
                let value: Double
                if encoded { value = slices.reduce(0) { $0 + out[$1] } / Double(rows) }
                else if hasEst { value = slices.reduce(0) { $0 + est[$1] } / Double(rows) }
                else { value = 0 }
                var color = encoded ? th.accent : (current ? th.cellNow : th.accent.opacity(0.32))
                if let h = hover, h / rows == col { color = th.accent2 }
                bars.append((value, color))
            }
            let mx = max(bars.map(\.value).max() ?? 1, 1)
            let w = (size.width - CGFloat(cols - 1) * gap) / CGFloat(cols)
            for (col, bar) in bars.enumerated() where bar.value > 0 {
                let h = max(2, CGFloat(bar.value / mx) * size.height)
                let r = CGRect(x: CGFloat(col) * (w + gap), y: size.height - h, width: w, height: h)
                ctx.fill(Path(r), with: .color(bar.color))
            }
        }
    }

    func Grid() -> some View {
        let th = themes.theme
        return GeometryReader { geo in
            let cellW = (geo.size.width - CGFloat(cols - 1) * gap) / CGFloat(cols)
            Canvas { ctx, _ in
                let done = model.doneSlice
                let started = model.outSeconds > 0
                let finished = model.pct >= 100
                let filled = model.sliceOut.prefix(done).filter { $0 > 0 }.sorted()
                let heavy = filled.count >= 8 ? filled[filled.count / 2] * 1.3 : Double.infinity
                for i in 0..<AppModel.sliceCount {
                    let col = i / rows, row = i % rows
                    let r = CGRect(x: CGFloat(col) * (cellW + gap), y: CGFloat(row) * (cellH + gap), width: cellW, height: cellH)
                    var c = th.cellTodo
                    if started || finished {
                        if i < done || finished { c = model.sliceOut[i] > heavy ? th.cellHeavy : th.cellDone }
                        else if i == done { c = th.cellNow }
                    }
                    if hover == i { c = th.accent2 }
                    ctx.fill(Path(r), with: .color(c))
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    let col = Int(p.x / (cellW + gap)), row = Int(p.y / (cellH + gap))
                    let i = col * rows + min(rows - 1, max(0, row))
                    hover = (col >= 0 && col < cols && i < AppModel.sliceCount) ? i : nil
                case .ended: hover = nil
                }
            }
        }
    }
}

struct BottomRow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    var body: some View {
        HStack(spacing: 10) {
            SettingsStrip().frame(width: 176)
            LogPanel()
        }
    }
}

struct SettingsStrip: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    var body: some View {
        let locked = model.isEncoding
        VStack(spacing: 0) {
            row("crf", "\(model.crf)", locked, minus: { model.crf = max(10, model.crf - 1); model.replan() }, plus: { model.crf = min(50, model.crf + 1); model.replan() })
            row("power", model.half ? "half" : "full", locked,
                minus: model.half ? nil : { model.half = true; model.replan() },
                plus: model.half ? { model.half = false; model.replan() } : nil)
            row("speed", model.slow ? "slow" : "normal", locked,
                minus: model.slow ? nil : { model.slow = true; model.replan() },
                plus: model.slow ? { model.slow = false; model.replan() } : nil)
        }
        .padding(8).overlay(Rectangle().stroke(themes.theme.border, lineWidth: 1))
    }

    /// Both buttons are always there while editable; the one that leads nowhere is greyed out.
    func row(_ name: String, _ value: String, _ locked: Bool, minus: (() -> Void)?, plus: (() -> Void)?) -> some View {
        let th = themes.theme
        return HStack(spacing: 4) {
            Text(th.label(name)).font(th.font(9)).foregroundColor(locked ? th.dimmer : th.dim).frame(width: 40, alignment: .leading)
            Spacer()
            if !locked { small("−", minus) }
            Text(th.label(value)).font(th.font(10)).foregroundColor(locked ? th.dimmer : th.text)
                .frame(width: 44, alignment: locked ? .trailing : .center)
            if !locked { small("+", plus) }
        }.frame(maxHeight: .infinity)
    }

    func small(_ s: String, _ action: (() -> Void)?) -> some View {
        let th = themes.theme
        return Button { action?() } label: {
            Text(s).font(th.font(11, .bold)).foregroundColor(action == nil ? th.border : th.accent).frame(width: 14, height: 14)
                .overlay(Rectangle().stroke(th.border, lineWidth: 1))
        }.buttonStyle(.plain).focusEffectDisabled().disabled(action == nil)
    }
}

struct LogPanel: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    var body: some View {
        let th = themes.theme
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(th.label("engine room | console")).font(th.font(10)).foregroundColor(th.dim)
                Spacer()
                Text(th.label("\(model.logCount) lines | log file in Library/Logs")).font(th.font(10)).foregroundColor(th.dimmer)
            }
            ScrollViewReader { proxy in
                ThemedScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(model.log) { l in
                            HStack(spacing: 6) {
                                Text(l.time).foregroundColor(th.dimmer)
                                Text(flat(l.text)).foregroundColor(color(l.kind, th)).lineLimit(1).truncationMode(.tail)
                            }
                            .font(th.font(10)).frame(height: 14, alignment: .leading).id(l.id)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: model.log.last?.id) {
                    if let last = model.log.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .padding(8).overlay(Rectangle().stroke(th.border, lineWidth: 1))
    }

    func flat(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func color(_ k: LogLine.Kind, _ th: Theme) -> Color {
        switch k {
        case .normal: return th.text
        case .notable: return th.accent
        case .warning: return th.warn
        case .system: return th.accent2
        case .dim: return th.dim
        }
    }
}

/// Real L/R level of the sound actually being played. Fast attack, slow release.
struct LevelPanel: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    private let segs = 24

    var body: some View {
        let th = themes.theme
        Panel(title: "level") {
            VStack(spacing: 3) {
                TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !model.meterAlive)) { tl in
                    Canvas { ctx, size in
                        let m = model.sound.meter
                        m.step(now: tl.date.timeIntervalSinceReferenceDate, rawL: model.sound.peakL, rawR: model.sound.peakR)
                        let gapX: CGFloat = 3              // same spacing and margins as the CPU columns
                        let barW = (size.width - gapX) / 2
                        let segH = (size.height - CGFloat(segs - 1)) / CGFloat(segs)
                        for (b, level) in [m.l, m.r].enumerated() {
                            let lit = Int((level * Double(segs)).rounded())
                            for i in 0..<segs {
                                let y = size.height - CGFloat(i + 1) * segH - CGFloat(i)
                                var c = th.cellTodo
                                if i < lit { c = i >= 20 ? th.warn : (i >= 16 ? th.warn.opacity(0.6) : th.accent) }
                                ctx.fill(Path(CGRect(x: CGFloat(b) * (barW + gapX), y: y, width: barW, height: segH)), with: .color(c))
                            }
                        }
                    }
                }
                HStack(spacing: 3) {
                    Text("L").frame(maxWidth: .infinity)
                    Text("R").frame(maxWidth: .infinity)
                }.font(th.font(9)).foregroundColor(th.dim)
            }.frame(maxWidth: .infinity)
        }
    }
}

/// The real macOS thermal state: 4 levels only, stacked from the bottom.
struct ThermalPanel: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    var body: some View {
        let th = themes.theme
        let level = min(3, max(0, model.thermal))
        Panel(title: "thermal") {
            VStack(spacing: 3) {
                VStack(spacing: 2) {
                    ForEach((0..<4).reversed(), id: \.self) { i in
                        Rectangle().fill(i <= level ? (level >= 2 ? th.warn : th.accent) : th.cellTodo).frame(maxWidth: .infinity)
                    }
                }.frame(maxHeight: .infinity)
                Text(th.label(["nominal", "fair", "serious", "critical"][level])).font(th.font(9)).foregroundColor(th.dim).lineLimit(1)
            }.frame(maxWidth: .infinity)
        }
    }
}
