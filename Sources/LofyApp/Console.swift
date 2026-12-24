import SwiftUI
import LofyEngine

/// Console screen. Vertical budget: header 20 · graphs 88 · block panel 132 · bottom row = rest.
struct ConsoleScreen: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 8) {
            HeaderBar()
            GraphRow().frame(height: 88)
            BlockPanel().frame(height: 132)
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
            Text("▪ " + th.label("Lofy This!")).font(th.font(14, .bold)).foregroundColor(th.accent)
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
        return "\(name) → \(plan.options.format.label) · < \(String(format: "%.1f", Double(plan.targetBytes) / 1e9)) GB"
    }

    @ViewBuilder var right: some View {
        let th = themes.theme
        switch model.stage {
        case .encoding:
            Text(String(format: "%.1f%% · ETA %@ · ×%.2f", model.pct, model.etaText, model.speed)).font(th.font(11)).foregroundColor(th.accent)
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
                    row(a.index, "audio", "\(a.language ?? "?") · \(a.codec) · \(a.channels) ch", locked: false)
                }
                ForEach(p.subtitles, id: \.index) { s in
                    let blocked = mp4 && s.isImage
                    row(s.index, "subs", "\(s.language ?? "?") · \(s.codec)" + (blocked ? " · image, not possible in MP4" : ""), locked: blocked)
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
            Panel(title: "bitrate / cap", value: String(format: "%@ / %.0f kbps", model.bitrate.last.map { String(format: "%.0f", $0) } ?? "–", cap)) {
                // Scale from the source bitrate when the cap is far above it (short clips): otherwise the graph is flat.
                Sparkline(values: model.bitrate, minV: 0, maxV: max(min(cap, srcKbps * 1.5) * 1.3, (model.bitrate.max() ?? 0) * 1.1),
                          ref: cap, lastAt: model.lastSampleAt, active: model.isEncoding)
            }
            Panel(title: "size proj", value: proj > 0 ? String(format: "%.2f GB", proj) : "–") {
                Sparkline(values: model.projectedGB, minV: 0, maxV: max(targetGB * 1.3, (model.projectedGB.max() ?? 0) * 1.1),
                          ref: targetGB, lastAt: model.lastSampleAt, active: model.isEncoding)
            }
            Panel(title: "cpu", value: String(format: "%.0f%%", (model.cores.reduce(0, +) / Double(max(1, model.cores.count))) * 100)) {
                CoreBars(cores: model.cores)
            }
            Panel(title: "thermal", value: ["nominal", "fair", "serious", "critical"][min(3, max(0, model.thermal))]) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 2) {   // real macOS thermal state has 4 levels only
                        ForEach(0..<4, id: \.self) { i in
                            Rectangle().fill(i <= model.thermal ? (model.thermal >= 2 ? th.warn : th.accent) : th.cellTodo).frame(height: 14)
                        }
                    }
                    Text(ratioText(src: src, proj: proj)).font(th.font(10)).foregroundColor(th.dim)
                }
            }
        }
    }

    func ratioText(src: Double, proj: Double) -> String {
        guard proj > 0, src > 0 else { return "ratio –" }
        return String(format: "ratio %.1f : 1 · saved ~%.1f GB (est.)", src / (proj * 1e9), (src - proj * 1e9) / 1e9)
    }
}

struct BlockPanel: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    @State private var hover: Int? = nil
    private let cols = 108, rows = 4, cellH: CGFloat = 10, gap: CGFloat = 1

    var body: some View {
        let th = themes.theme
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(th.label(model.sourceSlice.isEmpty ? (model.scanning ? "output weight per slice · reading source..." : "output weight per slice") : "output weight per slice · estimate ahead")).font(th.font(9)).foregroundColor(th.dim)
                Spacer()
                Text(readout).font(th.font(10)).foregroundColor(th.text)
            }.frame(height: 14)
            Curve().frame(height: 40)
            Grid().frame(height: CGFloat(rows) * cellH + CGFloat(rows - 1) * gap)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .overlay(Rectangle().stroke(th.border, lineWidth: 1))
    }

    var readout: String {
        let i = hover ?? model.doneSlice
        let s = model.sliceSeconds
        let range = "\(Format.clock(Double(i) * s))–\(Format.clock(Double(i + 1) * s))"
        let tag: String
        if !model.isEncoding && model.outSeconds == 0 { return "#\(i + 1) · \(range) · not encoded yet" }
        if i < model.doneSlice { tag = "encoded" } else if i == model.doneSlice && model.isEncoding { tag = "encoding" } else { tag = "not encoded yet" }
        let mb = model.sliceOut[i] / 1e6
        let who = hover != nil ? "hover" : "now"
        let est = model.sliceEstimate
        if est.count == AppModel.sliceCount, i >= model.doneSlice || model.outSeconds == 0 {
            return String(format: "%@ · %@ · #%d · %@ · source %.1f MB · est. output ~%.1f MB", who, tag, i + 1, range, model.sourceSlice[i] / 1e6, est[i] / 1e6)
        }
        return String(format: "%@ · %@ · #%d · %@ · output %.1f MB", who, tag, i + 1, range, mb)
    }

    /// Output weight per slice (real, solid). The source weight x ratio is drawn behind it: faint over what is already
    /// encoded (to compare), dashed ahead of the playhead (an estimate).
    func Curve() -> some View {
        let th = themes.theme
        return Canvas { ctx, size in
            let n = AppModel.sliceCount
            let vals = model.sliceOut
            let done = model.doneSlice
            let est = model.sliceEstimate
            let mx = max(vals.max() ?? 1, est.max() ?? 1, 1)
            if est.count == n {
                let head = model.outSeconds > 0 ? done : 0
                func pt(_ i: Int) -> CGPoint {
                    CGPoint(x: CGFloat(i) / CGFloat(n - 1) * size.width, y: size.height - CGFloat(est[i] / mx) * (size.height - 4))
                }
                var past = Path(), ahead = Path()
                if head > 0 { past.move(to: pt(0)); for i in 1...head { past.addLine(to: pt(i)) } }
                ahead.move(to: pt(head)); if head < n - 1 { for i in (head + 1)..<n { ahead.addLine(to: pt(i)) } }
                ctx.stroke(past, with: .color(th.dim.opacity(0.55)), lineWidth: 1)
                ctx.stroke(ahead, with: .color(th.accent2), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            var area = Path(), line = Path()
            area.move(to: CGPoint(x: 0, y: size.height))
            var started = false
            for i in 0...min(done, n - 1) where model.outSeconds > 0 {
                let x = CGFloat(i) / CGFloat(n - 1) * size.width
                let y = size.height - CGFloat(vals[i] / mx) * (size.height - 4)
                area.addLine(to: CGPoint(x: x, y: y))
                if !started { line.move(to: CGPoint(x: x, y: y)); started = true } else { line.addLine(to: CGPoint(x: x, y: y)) }
            }
            let px = CGFloat(done) / CGFloat(n - 1) * size.width
            area.addLine(to: CGPoint(x: px, y: size.height)); area.closeSubpath()
            ctx.fill(area, with: .color(th.cellDone))
            ctx.stroke(line, with: .color(th.accent), lineWidth: th.lineWidth)
            if model.outSeconds > 0 {
                ctx.fill(Path(CGRect(x: px, y: 0, width: 1.5, height: size.height)), with: .color(th.cellNow))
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
                    ctx.fill(Path(roundedRect: r, cornerRadius: th.cellRadius), with: .color(c))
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
        let th = themes.theme
        HStack(spacing: 10) {
            FormatPads().frame(width: 176)
            SettingsStrip().frame(width: 176)
            LevelPanel().frame(width: 92)
            LogPanel()
        }
    }
}

struct FormatPads: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    var body: some View {
        let th = themes.theme
        VStack(alignment: .leading, spacing: 6) {
            Text(th.label(model.isEncoding ? "format · locked ▪" : "format")).font(th.font(10)).foregroundColor(th.dimmer)
            HStack(spacing: 5) {
                pad(.h264, "mp4", "H.264")
                pad(.h265, "mkv", "H.265")
                pad(.av1, "mkv", "AV1")
            }
        }
        .padding(8).overlay(Rectangle().stroke(th.border, lineWidth: 1))
    }

    func pad(_ f: OutputFormat, _ big: String, _ small: String) -> some View {
        let th = themes.theme
        let on = model.format == f
        let mp4in = model.probe?.isMP4Family ?? false   // MP4 in: never offer anything else
        let enabled = !model.isEncoding && !mp4in
        return Button { model.choose(f) } label: {
            VStack(spacing: 2) {
                Text(th.label(big)).font(th.font(11, .bold))
                Text(small).font(th.font(9))
            }
            .foregroundColor(on ? th.bg : (enabled ? th.text : th.dimmer))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(on ? th.accent : Color.clear)
            .overlay(Rectangle().stroke(on ? th.accent : th.border, lineWidth: 1))
        }.buttonStyle(.plain).focusEffectDisabled().disabled(!enabled)
    }
}

struct SettingsStrip: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    var body: some View {
        let th = themes.theme
        let locked = model.isEncoding
        VStack(spacing: 0) {
            row("crf", "\(model.crf)", locked, minus: { model.crf = max(10, model.crf - 1); model.replan() }, plus: { model.crf = min(50, model.crf + 1); model.replan() })
            row("cap", model.plan.map { String(format: "%.0fk", $0.videoKbps) } ?? "–", true, minus: nil, plus: nil)
            row("scale", "source", true, minus: nil, plus: nil)
            row("power", model.half ? "half" : "full", locked, minus: { model.half.toggle(); model.replan() }, plus: nil)
            row("slow", model.slow ? "on" : "off", locked, minus: { model.slow.toggle(); model.replan() }, plus: nil)
            row("vol", model.muted ? "mute" : "\(Int((model.volume * 100).rounded()))", false,
                minus: { model.setVolume(model.volume - 0.05) }, plus: { model.setVolume(model.volume + 0.05) },
                tap: { model.toggleMute() })
        }
        .padding(8).overlay(Rectangle().stroke(th.border, lineWidth: 1))
    }

    func row(_ name: String, _ value: String, _ locked: Bool, minus: (() -> Void)?, plus: (() -> Void)?, tap: (() -> Void)? = nil) -> some View {
        let th = themes.theme
        let editable = !locked && minus != nil
        return HStack(spacing: 4) {
            Text(th.label(name)).font(th.font(9)).foregroundColor(locked ? th.dimmer : th.dim).frame(width: 40, alignment: .leading)
            Spacer()
            if editable {
                small("−") { minus?() }
                Text(value).font(th.font(10)).foregroundColor(th.text).frame(minWidth: 34)
                    .contentShape(Rectangle()).onTapGesture { tap?() }
                if let plus = plus { small("+") { plus() } } else { Color.clear.frame(width: 14) }
            } else {
                Text(value + (locked && name != "cap" && name != "scale" && name != "vol" ? " ▪" : "")).font(th.font(10)).foregroundColor(th.dimmer)
            }
        }.frame(maxHeight: .infinity)
    }

    func small(_ s: String, _ a: @escaping () -> Void) -> some View {
        let th = themes.theme
        return Button(action: a) {
            Text(s).font(th.font(11, .bold)).foregroundColor(th.accent).frame(width: 14, height: 14)
                .overlay(Rectangle().stroke(th.border, lineWidth: 1))
        }.buttonStyle(.plain).focusEffectDisabled()
    }
}

struct LogPanel: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    var body: some View {
        let th = themes.theme
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(th.label("engine room · console")).font(th.font(10)).foregroundColor(th.dim)
                Spacer()
                Text("\(model.logCount) lines · log file in ~/Library/Logs").font(th.font(10)).foregroundColor(th.dimmer)
            }
            ScrollViewReader { proxy in
                ThemedScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(model.log) { l in
                            HStack(spacing: 6) {
                                Text(l.time).foregroundColor(th.dimmer)
                                Text(l.text).foregroundColor(color(l.kind, th)).lineLimit(1).truncationMode(.tail)
                            }
                            .font(th.font(10)).frame(height: 14, alignment: .leading).id(l.id)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: model.log.count) { _ in
                    if let last = model.log.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .padding(8).overlay(Rectangle().stroke(th.border, lineWidth: 1))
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

/// Real L/R level of the sound actually being played. Fast attack, slow release, peak hold (LevelMeter).
struct LevelPanel: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var themes: ThemeStore
    private let segs = 24

    var body: some View {
        let th = themes.theme
        VStack(spacing: 4) {
            Text(th.label("level")).font(th.font(10)).foregroundColor(th.dim)
            TimelineView(.animation(minimumInterval: nil, paused: !model.meterAlive)) { tl in
                Canvas { ctx, size in
                    let m = model.sound.meter
                    m.step(now: tl.date.timeIntervalSinceReferenceDate, rawL: model.sound.peakL, rawR: model.sound.peakR)
                    let barW: CGFloat = 18, gapX: CGFloat = 8
                    let x0 = (size.width - (barW * 2 + gapX)) / 2
                    let segH = (size.height - CGFloat(segs - 1)) / CGFloat(segs)
                    for (b, pair) in [(m.l, m.pl), (m.r, m.pr)].enumerated() {
                        let lit = Int((pair.0 * Double(segs)).rounded())
                        let peak = pair.1 > 0.02 ? min(segs - 1, max(0, Int((pair.1 * Double(segs)).rounded()) - 1)) : -1
                        for i in 0..<segs {
                            let y = size.height - CGFloat(i + 1) * segH - CGFloat(i)
                            var c = th.cellTodo
                            if i < lit { c = i >= 20 ? th.warn : (i >= 16 ? th.warn.opacity(0.6) : th.accent) }
                            if i == peak { c = th.cellNow }
                            let r = CGRect(x: x0 + CGFloat(b) * (barW + gapX), y: y, width: barW, height: segH)
                            ctx.fill(Path(roundedRect: r, cornerRadius: th.cellRadius), with: .color(c))
                        }
                    }
                }
            }
            Text("L     R").font(th.font(9)).foregroundColor(th.dim)
            Button { model.nextSoundCharacter() } label: {
                Text(model.muted ? "mute" : model.soundChar.rawValue).font(th.font(10, .medium))
                    .foregroundColor(model.muted ? th.dimmer : th.accent2)
                    .frame(maxWidth: .infinity).frame(height: 16)
                    .overlay(Rectangle().stroke(th.border, lineWidth: 1))
            }
            .buttonStyle(.plain).focusEffectDisabled()
            .help("Sound character (click to change): " + model.soundChar.blurb)
        }
        .padding(8).overlay(Rectangle().stroke(th.border, lineWidth: 1))
    }
}
