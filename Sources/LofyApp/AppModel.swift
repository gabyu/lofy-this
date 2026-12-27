import Foundation
import SwiftUI
import AppKit
import LofyEngine

struct LogLine: Identifiable {
    enum Kind { case normal, notable, warning, system, dim }
    let id = UUID()
    let time: String
    let text: String
    let kind: Kind
}

final class AppModel: ObservableObject {
    enum Stage { case idle, pickFormat, console, encoding, done, failed(String) }
    static let sliceCount = 432

    @Published var stage: Stage = .idle
    @Published var probe: ProbeResult?
    @Published var format: OutputFormat = .h265
    @Published var crf = 25
    @Published var slow = false
    @Published var half = false
    @Published var plan: EncodePlan?

    // live encode data (all real: parsed from ffmpeg -progress, Mach CPU stats, ProcessInfo)
    @Published var fps: [Double] = []
    @Published var bitrate: [Double] = []
    @Published var projectedGB: [Double] = []
    @Published var pct = 0.0
    @Published var etaText = "--:--:--"
    @Published var speed = 0.0
    @Published var outSeconds = 0.0
    @Published var totalSize = 0.0
    @Published var sliceOut = [Double](repeating: 0, count: AppModel.sliceCount)
    /// Source video bytes per slice, from the packet pre-scan. Empty until the scan has finished.
    @Published var sourceSlice: [Double] = []
    @Published var scanning = false
    /// Measured subtitle bytes per stream (nil until the scan is done, or if it failed).
    private var subtitleBytes: [Int: Double]?
    /// Audio and subtitle streams the user unticked. Empty = keep all (the default for every new file).
    @Published var dropped: Set<Int> = []
    /// Set by "retry tighter": the safety margin for the second pass. nil = the format's default.
    private var marginOverride: Double?
    /// The last finished encode landed over the size target (so "retry tighter" is offered).
    @Published var overTarget = false
    private var lastSize: Int64 = 0
    private var scanner: SourceScanner?
    @Published var lastSampleAt = Date()
    @Published var cores: [Double] = []
    @Published var thermal = 0            // ProcessInfo.thermalState: 0 nominal ... 3 critical
    @Published var log: [LogLine] = []
    @Published var logCount = 0
    @Published var resultText = ""
    @Published var outputPath: String?
    // sound (playback settings, not encode settings: they stay live while encoding)
    @Published var muted = false
    @Published var meterAlive = false
    let sound = SoundEngine()
    private var lastPressure = 0.3

    private var job: EncodeJob?
    private var prevOut = 0.0, prevSize = 0.0
    private let cpu = CPUSampler()
    private var cpuTick = 0
    private var timer: Timer?
    private var logHandle: FileHandle?
    private let started = Date()

    init() {
        openLogFile()
        let d = UserDefaults.standard
        muted = d.bool(forKey: "soundMuted")
        sound.setCharacter(.wall)
        sound.setOutput(volume: Self.monitorVolume, muted: muted)
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.cpuTick += 1
            if self.cpuTick % 2 == 0 { self.cores = self.cpu.sample() }     // once a second
            self.thermal = ProcessInfo.processInfo.thermalState.rawValue
        }
        if (try? Tools.locate("ffmpeg")) == nil {
            addLog("ffmpeg not found. Install it with: brew install ffmpeg", .warning)
        }
    }

    var isEncoding: Bool { if case .encoding = stage { return true }; return false }
    var sliceSeconds: Double { (plan?.durationSeconds ?? probe?.durationSeconds ?? 1) / Double(AppModel.sliceCount) }
    var doneSlice: Int { min(AppModel.sliceCount - 1, Int(outSeconds / max(sliceSeconds, 0.001))) }

    // MARK: flow

    func load(_ url: URL) {
        guard !isEncoding else { return }
        addLog("open \(url.lastPathComponent)", .system)
        DispatchQueue.global().async {
            do {
                let p = try Prober.probe(url.path)
                DispatchQueue.main.async { self.setProbe(p) }
            } catch {
                DispatchQueue.main.async { self.stage = .failed("\(error)"); self.addLog("\(error)", .warning) }
            }
        }
    }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { load(url) }
    }

    private func setProbe(_ p: ProbeResult) {
        resetLive()
        probe = p
        startSourceScan(p)
        let v = p.video
        addLog("ffprobe: \(v.width)x\(v.height) \(String(format: "%.3f", v.fps)) fps \(v.codec) | \(p.audio.count) audio | \(p.subtitles.count) subs | \(Format.clock(p.durationSeconds)) | \(p.sizeBytes / 1_000_000) MB", .notable)
        addLog("video #\(v.index) | \(v.codec) | \(v.width)x\(v.height) | \(v.pixFmt)\(v.isHDR ? " | HDR" : "")", .dim)
        for a in p.audio {
            addLog("audio #\(a.index) | \(a.language ?? "?") | \(a.codec) | \(a.channels) ch | \(a.sampleRate) Hz", .dim)
        }
        for s in p.subtitles { addLog("subtitle #\(s.index) | \(s.language ?? "?") | \(s.codec)", .dim) }
        // MP4 in means MP4 / H.264 out, no choice.
        if p.isMP4Family { choose(.h264) } else { stage = .pickFormat }
    }

    func choose(_ f: OutputFormat) {
        guard !isEncoding else { return }
        format = f
        crf = Planner.defaultCRF(f)
        slow = false
        replan()
        stage = .console
        if let plan = plan {
            for w in plan.warnings { addLog(w, .warning) }
            for n in plan.notes { addLog(n, .dim) }
            addLog("plan: \(f.label) preset \(plan.preset) crf \(plan.crf) | video cap \(Int(plan.videoKbps)) kbps | target \(Format.size(Double(plan.targetBytes)))", .notable)
        }
    }

    /// Parameters can change until START.
    func replan() {
        guard let p = probe, !isEncoding else { return }
        plan = Planner.plan(probe: p, options: EncodeOptions(format: format, crf: crf, slow: slow, power: half ? .half : .full,
                                                             marginOverride: marginOverride, subtitleBytes: subtitleBytes,
                                                             droppedStreams: dropped), output: "OUTPUT")
    }

    func toggleTrack(_ index: Int) {
        guard !isEncoding else { return }
        if dropped.contains(index) { dropped.remove(index) } else { dropped.insert(index) }
        marginOverride = nil
        replan()
    }

    func reset() {
        guard !isEncoding else { return }
        scanner?.cancel(); scanner = nil; scanning = false; sourceSlice = []
        subtitleBytes = nil; marginOverride = nil; overTarget = false; dropped = []
        resetLive(); probe = nil; plan = nil; stage = .idle
    }

    /// Reads the source's packet sizes in the background (lowest priority) for the source-weight curve.
    private func startSourceScan(_ p: ProbeResult) {
        scanner?.cancel()
        sourceSlice = []; subtitleBytes = nil; dropped = []; marginOverride = nil; overTarget = false; scanning = true
        let s = SourceScanner(path: p.path, durationSeconds: p.durationSeconds, slices: AppModel.sliceCount,
                              videoStream: p.video.index, subtitleStreams: p.subtitles.map { $0.index })
        scanner = s
        let t0 = Date()
        s.start { [weak self, weak s] result, packets in
            DispatchQueue.main.async {
                guard let self = self, let s = s, self.scanner === s else { return }
                self.scanning = false
                if let r = result {
                    self.sourceSlice = r.slices
                    self.subtitleBytes = r.subtitleBytes
                    let subMB = r.subtitleBytes.values.reduce(0, +) / 1e6
                    self.addLog(String(format: "source read: %d video packets, subtitles %.1f MB, in %.1f s", packets, subMB, Date().timeIntervalSince(t0)), .dim)
                    self.replan()     // the budget now knows the real subtitle weight
                } else {
                    self.addLog("source scan did not finish: no source curve, subtitles not counted in the size budget", .warning)
                }
            }
        }
    }

    /// Output bytes per source video byte. Measured once a few slices are done; before that, the ratio that would land
    /// exactly on the size target (an assumption: audio and container overhead are not separated out).
    var weightRatio: Double? {
        guard sourceSlice.count == AppModel.sliceCount else { return nil }
        let done = doneSlice
        if outSeconds > 0, done >= 3 {
            let o = sliceOut.prefix(done).reduce(0, +), s = sourceSlice.prefix(done).reduce(0, +)
            if o > 0, s > 0 { return o / s }
        }
        let total = sourceSlice.reduce(0, +)
        guard total > 0, let t = plan?.targetBytes else { return nil }
        return Double(t) / total
    }
    /// Estimated output bytes per slice (source weight x ratio). An estimate, never shown as a measurement.
    var sliceEstimate: [Double] {
        guard let r = weightRatio else { return [] }
        return sourceSlice.map { $0 * r }
    }

    private var lastMilestone = 0

    private func resetLive() {
        fps = []; bitrate = []; projectedGB = []; pct = 0; etaText = "--:--:--"; speed = 0
        outSeconds = 0; totalSize = 0; prevOut = 0; prevSize = 0
        sliceOut = [Double](repeating: 0, count: AppModel.sliceCount)
        resultText = ""; outputPath = nil; lastMilestone = 0
    }

    func start(replacing: Bool = false) {
        guard let plan = plan, let probe = probe, !isEncoding, !scanning else { return }
        resetLive()
        overTarget = false
        let job = EncodeJob(plan: plan, source: probe.path, replaceExisting: replacing)
        self.job = job
        outputPath = job.finalPath
        if !replacing && FileManager.default.fileExists(atPath: job.finalPath) {
            addLog("output already exists, not overwriting: \(job.finalPath)", .warning)
            addLog("delete or rename it, then press start again", .warning)
            return
        }
        addLog("source: \(probe.path)", .dim)
        addLog("output: \(job.finalPath)", .dim)
        addLog("tools: \((try? Tools.locate("ffmpeg")) ?? "ffmpeg not found") | \(ProcessInfo.processInfo.activeProcessorCount) cores | safety margin \(Int(plan.marginFraction * 100))%", .dim)
        addLog("ffmpeg " + plan.ffmpegArgs.joined(separator: " "), .dim)
        addLog("start | threads \(plan.threads) | power \(plan.options.power.rawValue) | idle sleep blocked", .system)
        stage = .encoding
        lastSampleAt = Date()
        meterAlive = true
        lastPressure = 0.3
        if let a = probe.audio.first(where: { !dropped.contains($0.index) }) {
            sound.start(source: probe.path, audioIndex: a.index) { [weak self] msg in
                DispatchQueue.main.async { self?.addLog(msg, .system) }
            }
        } else {
            addLog("sound: this file has no audio track", .system)
        }
        job.onProgress = { [weak self] s in DispatchQueue.main.async { self?.ingest(s) } }
        job.onLog = { [weak self] line in DispatchQueue.main.async { self?.ingestFFmpeg(line) } }
        let t0 = Date()
        DispatchQueue.global(qos: plan.options.power == .half ? .utility : .userInitiated).async {
            var failure: Error?
            do { try job.run() } catch { failure = error }
            DispatchQueue.main.async { self.finished(job: job, failure: failure, elapsed: Date().timeIntervalSince(t0)) }
        }
    }

    func cancel() {
        guard isEncoding else { return }
        addLog("cancel requested", .warning)
        job?.cancel()
    }

    /// For quitting: stop ffmpeg and remove the partial file now (the normal cleanup runs on a thread that would be killed with the app).
    func cancelAndCleanUp() {
        scanner?.cancel()
        guard isEncoding, let job = job else { return }
        sound.stop()
        job.cancel()
        try? FileManager.default.removeItem(atPath: job.partPath)
    }

    private func stopSound() {
        sound.stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.meterAlive = false }
    }

    /// Loudness of the sound heard while compressing. Fixed; never applied to the output file.
    static let monitorVolume = 0.6

    func toggleMute() {
        muted.toggle()
        sound.setOutput(volume: Self.monitorVolume, muted: muted)
        UserDefaults.standard.set(muted, forKey: "soundMuted")
    }

    private func finished(job: EncodeJob, failure: Error?, elapsed: TimeInterval) {
        stopSound()
        if job.cancelled {
            addLog("cancelled, partial file deleted", .warning)
            resetLive(); stage = .console; return
        }
        if let e = failure {
            addLog("\(e)", .warning)
            stage = .failed("\(e)"); return
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: job.finalPath)[.size] as? Int64) ?? 0
        lastSize = size
        let verdict: String
        switch SizeGuard.verdict(actual: size, target: job.plan.targetBytes) {
        case .under(let slack):
            verdict = String(format: "under target by %.1f%%", slack * 100)
            overTarget = false
        case .over(let excess):
            overTarget = true
            if SizeGuard.retryMargin(actual: size, target: job.plan.targetBytes, previousMargin: job.plan.marginFraction) != nil {
                verdict = String(format: "OVER TARGET by %.1f%% | retry tighter ≈ %@", excess * 100, Format.clock(elapsed))
            } else {
                verdict = String(format: "OVER TARGET by %.1f%% | tightening cannot fix it", excess * 100)
                overTarget = false      // tightening alone cannot fix it: no retry button
            }
        }
        resultText = "\(Format.size(Double(size))) | \(verdict) | \(Format.clock(elapsed))"
        addLog("done: \(job.finalPath) | \(resultText)", .notable)
        if overTarget { addLog("the file is kept as is. \"retry tighter\" re-encodes with a lower cap and swaps it in only if it completes.", .warning) }
        addLog(String(format: "source %.1f MB -> output %.1f MB | average speed x%.2f", Double(probe?.sizeBytes ?? 0) / 1e6,
                      Double(size) / 1e6, elapsed > 0 ? (plan?.durationSeconds ?? 0) / elapsed : 0), .notable)
        pct = 100
        stage = .done
        if Chord.enabled { ChordPlayer.shared.play() }
    }

    /// Second pass after an over-target result: a lower rate cap, computed from how far over the first one landed.
    func retryTighter() {
        guard overTarget, case .done = stage, let plan = plan,
              let m = SizeGuard.retryMargin(actual: lastSize, target: plan.targetBytes, previousMargin: plan.marginFraction) else { return }
        marginOverride = m
        replan()
        addLog(String(format: "retry: safety margin %.1f%% (was %.1f%%), the first file stays until the new one is complete", m * 100, plan.marginFraction * 100), .system)
        stage = .console
        start(replacing: true)
    }

    func reveal() {
        if let p = outputPath { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
    }

    // MARK: progress

    private func ingest(_ s: ProgressSample) {
        guard let plan = plan else { return }
        let dur = plan.durationSeconds
        let dOut = s.outTimeSeconds - prevOut
        let dSize = Double(s.totalSize) - prevSize
        if dOut > 0.01 {
            let kbps = dSize * 8 / 1000 / dOut          // instantaneous, not ffmpeg's running average
            bitrate.append(max(0, kbps))
            distribute(deltaBytes: dSize, from: prevOut, to: s.outTimeSeconds)
            // Encoder "pressure" for the sound: bits spent now relative to the reference bitrate (the cap, or the source if lower).
            // Square root so that typical encodes sit mid-range. STARTING VALUE, to tune by ear.
            let srcKbps = Double(probe?.sizeBytes ?? 0) * 8 / 1000 / max(1, probe?.durationSeconds ?? 1)
            let ref = max(1, min(plan.videoKbps, srcKbps))
            lastPressure = min(1, (max(0, kbps) / ref).squareRoot())
        }
        sound.update(outTime: s.outTimeSeconds, speed: s.speed, pressure: lastPressure)
        prevOut = s.outTimeSeconds; prevSize = Double(s.totalSize)
        outSeconds = s.outTimeSeconds
        totalSize = Double(s.totalSize)
        fps.append(s.fps)
        speed = s.speed
        pct = min(100, s.outTimeSeconds / dur * 100)
        if pct > 1 { projectedGB.append(totalSize / (pct / 100) / 1e9) }
        if s.speed > 0.01 { etaText = Format.clock((dur - s.outTimeSeconds) / s.speed) }
        if fps.count > 120 { fps.removeFirst(fps.count - 120) }
        if bitrate.count > 120 { bitrate.removeFirst(bitrate.count - 120) }
        if projectedGB.count > 120 { projectedGB.removeFirst(projectedGB.count - 120) }
        lastSampleAt = Date()
        addLog(String(format: "frame %d | %.1f fps | %.1f MiB | at %@ | %.0f kbps | x%.2f",
                      s.frame, s.fps, Double(s.totalSize) / 1_048_576, Format.clock(s.outTimeSeconds), s.bitrateKbps, s.speed), .dim)
        let step = Int(pct / 10)
        if step > lastMilestone && step < 10 {
            lastMilestone = step
            addLog(String(format: "%d%% done | %.1f MB written | projected %.2f GB | ETA %@ | thermal %@",
                          step * 10, totalSize / 1e6, projectedGB.last ?? 0, etaText,
                          ["nominal", "fair", "serious", "critical"][min(3, max(0, thermal))]), .notable)
        }
    }

    /// Spreads the bytes written between two progress ticks over the slices they cover.
    private func distribute(deltaBytes: Double, from t0: Double, to t1: Double) {
        var out = sliceOut
        SliceWeights.distribute(&out, deltaBytes: deltaBytes, from: t0, to: t1, sliceSeconds: sliceSeconds)
        sliceOut = out
    }

    private func ingestFFmpeg(_ line: String) {
        let l = line.lowercased()
        let kind: LogLine.Kind = (l.contains("error") || l.contains("warn")) ? .warning : .normal
        addLog(line, kind)
    }

    // MARK: log

    func addLog(_ text: String, _ kind: LogLine.Kind, quiet: Bool = false) {
        let t = Format.clock(Date().timeIntervalSince(started))
        writeLogFile("\(t) \(text)\n")
        if quiet { logCount += 1; return }   // progress lines go to the file, not the scroll
        log.append(LogLine(time: t, text: text, kind: kind))
        if log.count > 400 { log.removeFirst(log.count - 400) }
        logCount += 1
    }

    private func openLogFile() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Lofy This")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("lofy-\(f.string(from: Date())).log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        logHandle = try? FileHandle(forWritingTo: url)
    }

    private func writeLogFile(_ s: String) {
        if let d = s.data(using: .utf8) { try? logHandle?.write(contentsOf: d) }
    }
}
