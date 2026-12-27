import Foundation
import LofyEngine

func usage() -> Never {
    print("""
    lofy: command-line front end of the LOFY This engine (milestone 2)

      lofy probe <file>
      lofy plan   <file> --format h264|h265|av1 [--crf N] [--slow] [--half] [--target-mb N]
      lofy encode <file> --format h264|h265|av1 [--crf N] [--slow] [--half] [--target-mb N]
                         [--sample-start S --sample-seconds D]
                         [--margin PCT]   safety margin, % of the target (default per format; 0 = raw, to measure the overshoot)
                         [--drop 2,3]     stream numbers (see probe) of audio or subtitle tracks to leave out
                         [--guarantee]    if the result is over the target, re-encode once with a tighter cap

    Output is written next to the source as <name>.lofy.mp4 (h264), <name>.lofy.h265.mkv or <name>.lofy.av1.mkv (never overwrites the source).
    """)
    exit(2)
}

var args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first, args.count >= 2 else { usage() }
args.removeFirst()
let file = args.removeFirst()

func opt(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func flag(_ name: String) -> Bool { args.contains(name) }

func fmtTime(_ s: Double) -> String {
    let t = Int(s); return String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
}

do {
    let probe = try Prober.probe(file)
    if cmd == "probe" {
        let v = probe.video
        print("file       \(probe.path)")
        print("container  \(probe.container)   size \(probe.sizeBytes / 1_000_000) MB   duration \(fmtTime(probe.durationSeconds))")
        print("video      \(v.codec) \(v.width)x\(v.height) @ \(String(format: "%.3f", v.fps)) fps  \(v.pixFmt)  HDR=\(v.isHDR)")
        for a in probe.audio { print("audio #\(a.index)  \(a.codec) \(a.channels)ch \(a.sampleRate)Hz \(a.bitrateKbps.map { String(format: "%.0f kbps", $0) } ?? "?") \(a.language ?? "")") }
        for s in probe.subtitles { print("sub   #\(s.index)  \(s.codec) \(s.language ?? "") \(s.isImage ? "(image)" : "(text)")") }
        print("chapters   \(probe.chapterCount)")
        exit(0)
    }
    guard let fs = opt("--format"), let format = OutputFormat(rawValue: fs) else { usage() }
    // Subtitle bytes count against the size budget: measure them (a quick read of the container, no decoding).
    var subBytes: [Int: Double]? = nil
    if !probe.subtitles.isEmpty {
        let sem = DispatchSemaphore(value: 0)
        let scanner = SourceScanner(path: file, durationSeconds: probe.durationSeconds, slices: 1,
                                    videoStream: probe.video.index, subtitleStreams: probe.subtitles.map { $0.index })
        scanner.start { r, _ in subBytes = r?.subtitleBytes; sem.signal() }
        sem.wait()
    }
    var options = EncodeOptions(format: format,
                                crf: opt("--crf").flatMap(Int.init),
                                slow: flag("--slow"),
                                power: flag("--half") ? .half : .full,
                                targetBytesOverride: opt("--target-mb").flatMap { Int64($0) }.map { $0 * 1_000_000 },
                                sampleStart: opt("--sample-start").flatMap(Double.init),
                                sampleDuration: opt("--sample-seconds").flatMap(Double.init),
                                marginOverride: opt("--margin").flatMap(Double.init).map { $0 / 100 },
                                subtitleBytes: subBytes,
                                droppedStreams: Set((opt("--drop") ?? "").split(separator: ",").compactMap { Int($0) }))
    var plan = Planner.plan(probe: probe, options: options, output: "OUTPUT")
    print("plan       \(format.label)  preset=\(plan.preset) crf=\(plan.crf) threads=\(plan.threads)")
    print(String(format: "budget     target %.0f MB over %@  audio %.0f kbps  overhead %.0f kbps  => video cap %.0f kbps",
                 Double(plan.targetBytes) / 1e6, fmtTime(plan.durationSeconds), plan.audioKbps, plan.overheadKbps, plan.videoKbps))
    for w in plan.warnings { print("WARNING    \(w)") }
    for n in plan.notes { print("note       \(n)") }
    print("ffmpeg     " + plan.ffmpegArgs.map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " "))
    if cmd == "plan" { exit(0) }
    guard cmd == "encode" else { usage() }

    func runOnce(_ plan: EncodePlan, replacing: Bool) -> (path: String, size: Int64, seconds: Double)? {
        let job = EncodeJob(plan: plan, source: file, replaceExisting: replacing)
        signal(SIGINT, SIG_IGN)
        let sig = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sig.setEventHandler { print("\ncancelling..."); job.cancel() }
        sig.resume()

        var lastPrint = Date.distantPast
        job.onProgress = { s in
            guard Date().timeIntervalSince(lastPrint) > 1 || s.ended else { return }
            lastPrint = Date()
            let pct = min(100, s.outTimeSeconds / plan.durationSeconds * 100)
            let projected = pct > 0.5 ? Double(s.totalSize) / (pct / 100) / 1e6 : 0
            FileHandle.standardError.write(Data(String(format: "\r%5.1f%%  %@  %.1f fps  %.2fx  %.0f kbps  out %.1f MB  projected %.0f MB (target %.0f)   ",
                pct, fmtTime(s.outTimeSeconds), s.fps, s.speed, s.bitrateKbps, Double(s.totalSize) / 1e6, projected, Double(plan.targetBytes) / 1e6).utf8))
        }
        let started = Date()
        let done = DispatchSemaphore(value: 0)
        var failure: Error?
        DispatchQueue.global().async { do { try job.run() } catch { failure = error }; done.signal() }
        while done.wait(timeout: .now() + 0.2) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        print("")
        sig.cancel()
        if let e = failure { print("FAILED: \(e)"); return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: job.finalPath)[.size] as? Int64) ?? 0
        return (job.finalPath, size, Date().timeIntervalSince(started))
    }
    func report(_ r: (path: String, size: Int64, seconds: Double), _ plan: EncodePlan) -> SizeVerdict {
        let v = SizeGuard.verdict(actual: r.size, target: plan.targetBytes)
        let text: String
        switch v {
        case .under(let s): text = String(format: "UNDER TARGET by %.1f%%", s * 100)
        case .over(let e):  text = String(format: "OVER TARGET by %.1f%%", e * 100)
        }
        print(String(format: "done in %@  ->  %@  %.1f MB  (target %.0f MB, margin %.0f%%)  %@",
                     fmtTime(r.seconds), r.path, Double(r.size) / 1e6, Double(plan.targetBytes) / 1e6, plan.marginFraction * 100, text))
        return v
    }

    guard let first = runOnce(plan, replacing: false) else { exit(1) }
    var verdict = report(first, plan)
    if case .over = verdict, flag("--guarantee") {
        guard let m = SizeGuard.retryMargin(actual: first.size, target: plan.targetBytes, previousMargin: plan.marginFraction) else {
            print("cannot reach the target by tightening the cap alone (the source is too hard for this size)."); exit(3)
        }
        print(String(format: "retrying with safety margin %.1f%% (first result %.1f MB)", m * 100, Double(first.size) / 1e6))
        options.marginOverride = m
        plan = Planner.plan(probe: probe, options: options, output: "OUTPUT")
        guard let second = runOnce(plan, replacing: true) else { print("retry failed: the first file was kept."); exit(1) }
        verdict = report(second, plan)
    }
    if case .over = verdict { exit(3) }
} catch {
    print("error: \(error)")
    exit(1)
}
