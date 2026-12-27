import Foundation

public enum OutputFormat: String, CaseIterable {
    case h264 = "h264"   // MP4 / H.264
    case h265 = "h265"   // MKV / H.265 10-bit
    case av1  = "av1"    // MKV / AV1

    public var container: String { self == .h264 ? "mp4" : "mkv" }
    public var muxer: String { self == .h264 ? "mp4" : "matroska" }
    /// Everything after the source's base name. H.265 and AV1 share the .mkv container, so the codec is
    /// part of the name; that way both can sit next to the same source without colliding.
    public var outputSuffix: String {
        switch self {
        case .h264: return ".lofy.mp4"
        case .h265: return ".lofy.h265.mkv"
        case .av1:  return ".lofy.av1.mkv"
        }
    }
    /// Where the encoded file goes: next to the source, `<name><suffix>`.
    public func outputPath(forSource source: String) -> String {
        let url = URL(fileURLWithPath: source)
        let base = url.deletingPathExtension().lastPathComponent
        return url.deletingLastPathComponent().path + "/" + base + outputSuffix
    }
    public var label: String {
        switch self {
        case .h264: return "MP4 H.264"
        case .h265: return "MKV H.265 10-bit"
        case .av1: return "MKV AV1"
        }
    }
    /// Share of the size target kept back because the encoder's rate cap overshoots a little.
    /// STARTING VALUES from short clips (x264/x265 ~2% over, SVT-AV1 up to +25% on a worst-case noisy clip).
    /// The benchmark (and `lofy encode --margin 0`) measures the real overshoot; then these get calibrated.
    public var defaultSafetyMargin: Double {
        switch self {
        case .h264, .h265: return 0.03
        case .av1: return 0.15
        }
    }
    /// Highest video cap the encoder accepts (or could ever need). A very short source makes the size budget
    /// astronomically large; ffmpeg counts in 32-bit bit/s and SVT-AV1 stops at 100 Mbit/s.
    public var maxVideoKbps: Double { self == .av1 ? 100_000 : 500_000 }
    /// Size target of a film of `referenceSeconds`, bytes. The actual target follows the duration.
    public static let referenceSeconds: Double = 7200
    public var referenceTargetBytes: Int64 {
        switch self {
        case .h264: return 2_500_000_000
        case .h265, .av1: return 2_000_000_000
        }
    }
    /// Size target for a given duration: proportional to the two-hour reference, longer or shorter.
    public func targetBytes(forDuration seconds: Double) -> Int64 {
        Int64((Double(referenceTargetBytes) * max(0, seconds) / Self.referenceSeconds).rounded())
    }
}

public enum PowerMode: String { case full, half }

public struct EncodeOptions {
    public var format: OutputFormat
    public var crf: Int?              // nil = per-format default (to be set from the benchmark)
    public var slow: Bool
    public var power: PowerMode
    public var targetBytesOverride: Int64?
    /// Optional trim for tests/benchmarks: start and duration in seconds.
    public var sampleStart: Double?
    public var sampleDuration: Double?
    /// Fraction of the target held back (0...0.6). nil = the format's default; 0 = raw, to measure the overshoot.
    public var marginOverride: Double?
    /// Measured bytes of each subtitle stream of the source (stream index -> bytes). nil = not measured.
    public var subtitleBytes: [Int: Double]?
    /// Source stream indexes (audio or subtitle) the user chose not to keep. Default: keep everything.
    public var droppedStreams: Set<Int> = []
    public init(format: OutputFormat, crf: Int? = nil, slow: Bool = false, power: PowerMode = .full,
                targetBytesOverride: Int64? = nil, sampleStart: Double? = nil, sampleDuration: Double? = nil,
                marginOverride: Double? = nil, subtitleBytes: [Int: Double]? = nil, droppedStreams: Set<Int> = []) {
        self.droppedStreams = droppedStreams
        self.format = format; self.crf = crf; self.slow = slow; self.power = power
        self.targetBytesOverride = targetBytesOverride
        self.sampleStart = sampleStart; self.sampleDuration = sampleDuration
        self.marginOverride = marginOverride; self.subtitleBytes = subtitleBytes
    }
}

/// Everything decided before ffmpeg starts. Printable, so the UI "engine room" can show it as-is.
public struct EncodePlan {
    public var options: EncodeOptions
    public var durationSeconds: Double
    public var targetBytes: Int64
    /// Fraction of the target held back for the encoder's overshoot, and the subtitle bytes reserved.
    public var marginFraction: Double = 0
    public var subtitleReserveBytes: Double = 0
    /// What the video rate cap is actually computed from: target x (1 - margin) - subtitles.
    public var budgetBytes: Double = 0
    public var audioKbps: Double
    public var overheadKbps: Double
    public var videoKbps: Double
    public var crf: Int
    /// Picture size of the output: the source's, or reduced to fit 1080p.
    public var outputWidth: Int = 0
    public var outputHeight: Int = 0
    public var preset: String
    public var threads: Int
    public var ffmpegArgs: [String]
    public var warnings: [String]
    public var notes: [String]
}

public enum Planner {
    // STARTING POINTS. Not validated: the benchmark sets the real defaults.
    public static func defaultCRF(_ f: OutputFormat) -> Int {
        switch f { case .h264: return 22; case .h265: return 25; case .av1: return 32 }
    }
    static func preset(_ f: OutputFormat, slow: Bool) -> String {
        switch f {
        case .h264: return slow ? "veryslow" : "slow"
        case .h265: return slow ? "slower" : "slow"
        case .av1:  return slow ? "4" : "6"
        }
    }

    /// The largest picture of the same shape that fits in 1920x1080 (1080x1920 for portrait), with even sides.
    /// A source that already fits is left alone.
    public static func fitted(width: Int, height: Int) -> (Int, Int) {
        let (maxW, maxH) = width >= height ? (1920, 1080) : (1080, 1920)
        guard width > maxW || height > maxH else { return (width, height) }
        let k = min(Double(maxW) / Double(width), Double(maxH) / Double(height))
        func even(_ x: Double) -> Int { max(2, Int((x / 2 + 1e-6).rounded(.down)) * 2) }
        return (even(Double(width) * k), even(Double(height) * k))
    }

    public static func plan(probe: ProbeResult, options: EncodeOptions, output: String,
                            cpuCount: Int = ProcessInfo.processInfo.activeProcessorCount) -> EncodePlan {
        var warnings: [String] = []
        var notes: [String] = []
        let f = options.format
        let duration = options.sampleDuration ?? probe.durationSeconds
        let target = options.targetBytesOverride ?? f.targetBytes(forDuration: duration)

        // ---- audio: re-encode every kept track to AAC (aac_at); never downmix silently.
        var audioKbpsTotal = 0.0
        var audioArgs: [String] = []
        let keptAudio = probe.audio.filter { !options.droppedStreams.contains($0.index) }
        for (n, a) in keptAudio.enumerated() {
            let kbps = a.channels <= 2 ? 128.0 : (a.channels <= 6 ? 384.0 : 512.0)
            audioKbpsTotal += kbps
            audioArgs += ["-c:a:\(n)", "aac_at", "-b:a:\(n)", "\(Int(kbps))k"]
        }
        if probe.audio.isEmpty { notes.append("No audio track.") }
        else if keptAudio.isEmpty { warnings.append("All audio tracks are dropped: the output will be silent.") }

        // ---- subtitles: copy; MP4 cannot hold image subs.
        var subArgs: [String] = []
        var subMap: [String] = []
        let chosenSubs = probe.subtitles.filter { !options.droppedStreams.contains($0.index) }
        for s in chosenSubs {
            if f == .h264 && s.isImage {
                warnings.append("Subtitle track #\(s.index) (\(s.codec)) is an image subtitle and cannot be kept in MP4: dropped.")
                continue
            }
            subMap += ["-map", "0:\(s.index)"]
        }
        if !subMap.isEmpty { subArgs = ["-c:s", f == .h264 ? "mov_text" : "copy"] }

        // ---- size budget: video_kbps = budget*8/duration/1000 - audio - overhead,
        //      budget = target x (1 - safety margin) - kept subtitles (measured by the source scan).
        let margin = min(0.6, max(0, options.marginOverride ?? f.defaultSafetyMargin))
        var subReserve = 0.0
        let keptSubs = chosenSubs.filter { !(f == .h264 && $0.isImage) }
        if !keptSubs.isEmpty {
            if let measured = options.subtitleBytes {
                // A trimmed run (tests, benchmark) only carries its share of the subtitles.
                let share = min(1, duration / max(probe.durationSeconds, 1))
                subReserve = keptSubs.reduce(0) { $0 + (measured[$1.index] ?? 0) } * share
                notes.append(String(format: "Subtitles: %d kept, %.1f MB reserved in the budget.", keptSubs.count, subReserve / 1e6))
            } else {
                warnings.append("Subtitle size not measured yet: it is not counted in the budget.")
            }
        }
        let budget = max(0, Double(target) * (1 - margin) - subReserve)
        notes.append(String(format: "Size guard: target %.0f MB, safety margin %.0f%%, video budget from %.0f MB.",
                            Double(target) / 1e6, margin * 100, budget / 1e6))
        let overhead = max(8.0, 0.01 * (budget * 8 / duration / 1000)) // ~1% mux overhead
        var videoKbps = budget * 8 / duration / 1000 - audioKbpsTotal - overhead
        if videoKbps < 200 {
            warnings.append("Video budget is only \(Int(max(videoKbps, 0))) kbps: too low for this duration. Consider downscaling.")
            videoKbps = max(videoKbps, 200)
        }
        videoKbps = min(videoKbps, f.maxVideoKbps)
        // Never ask for more than the source gives.
        let sourceKbps = Double(probe.sizeBytes) * 8 / probe.durationSeconds / 1000
        if sourceKbps < videoKbps + audioKbpsTotal {
            notes.append(String(format: "Source (%.0f kbps total) is already below the budget; the file may not shrink much.", sourceKbps))
        }
        if probe.video.isHDR { warnings.append("HDR source: HDR metadata handling is not implemented yet (policy to be decided).") }
        if f == .h264 && ["hevc", "av1", "vp9"].contains(probe.video.codec) {
            warnings.append("Source is \(probe.video.codec): re-encoding to H.264 may produce a bigger file.")
        }

        // ---- threads (power mode). Approximation, not an exact 50%.
        let threads = options.power == .full ? cpuCount : max(1, cpuCount / 2)
        let crf = options.crf ?? defaultCRF(f)
        let pre = preset(f, slow: options.slow)
        let b = Int(videoKbps.rounded())

        var v: [String] = []
        switch f {
        case .h264:
            v = ["-c:v", "libx264", "-preset", pre, "-crf", "\(crf)", "-profile:v", "high", "-pix_fmt", "yuv420p",
                 "-maxrate", "\(b)k", "-bufsize", "\(2 * b)k", "-threads", "\(threads)"]
        case .h265:
            v = ["-c:v", "libx265", "-preset", pre, "-crf", "\(crf)", "-pix_fmt", "yuv420p10le",
                 "-x265-params", "vbv-maxrate=\(b):vbv-bufsize=\(2 * b):pools=\(threads):log-level=info"]
        case .av1:
            // ASSUMPTION: `mbr` (max bitrate in CRF mode) is accepted by the installed SVT-AV1. Verified at run time.
            v = ["-c:v", "libsvtav1", "-preset", pre, "-crf", "\(crf)", "-pix_fmt", "yuv420p10le",
                 "-svtav1-params", "mbr=\(b):lp=\(threads)"]
        }

        // ---- anything larger than 1920x1080 (2K, 4K) is reduced to fit inside it, keeping its shape.
        let (outW, outH) = fitted(width: probe.video.width, height: probe.video.height)
        if outW != probe.video.width || outH != probe.video.height {
            // Orientation is read inside the filter: ffmpeg applies a rotation flag before it.
            v += ["-vf", "scale=w='if(gte(iw,ih),1920,1080)':h='if(gte(iw,ih),1080,1920)'"
                  + ":force_original_aspect_ratio=decrease:force_divisible_by=2:flags=lanczos"]
            notes.append("Picture reduced from \(probe.video.width)x\(probe.video.height) to \(outW)x\(outH).")
        }

        var args: [String] = ["-hide_banner", "-y", "-nostdin"]
        if let s = options.sampleStart { args += ["-ss", String(s)] }
        args += ["-i", probe.path]
        if let d = options.sampleDuration { args += ["-t", String(d)] }
        args += ["-map", "0:v:0"]
        for a in keptAudio { args += ["-map", "0:\(a.index)"] }
        args += subMap
        args += ["-map_chapters", "0", "-map_metadata", "0"]
        args += v + audioArgs + subArgs
        args += ["-f", f.muxer, "-progress", "pipe:1", "-nostats", output]

        return EncodePlan(options: options, durationSeconds: duration, targetBytes: target,
                          marginFraction: margin, subtitleReserveBytes: subReserve, budgetBytes: budget,
                          audioKbps: audioKbpsTotal, overheadKbps: overhead, videoKbps: videoKbps,
                          crf: crf, outputWidth: outW, outputHeight: outH, preset: pre, threads: threads, ffmpegArgs: args,
                          warnings: warnings, notes: notes)
    }
}
