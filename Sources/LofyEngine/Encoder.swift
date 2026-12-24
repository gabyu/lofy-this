import Foundation

/// One snapshot parsed from ffmpeg `-progress pipe:1` (a block of key=value lines ending in progress=...).
public struct ProgressSample {
    public var frame: Int = 0
    public var fps: Double = 0
    public var bitrateKbps: Double = 0
    public var totalSize: Int64 = 0
    public var outTimeSeconds: Double = 0
    public var speed: Double = 0
    public var ended = false
}

/// Incremental parser: feed lines, get a sample at each `progress=` line.
public struct ProgressParser {
    private var cur = ProgressSample()
    public init() {}
    public mutating func feed(line: String) -> ProgressSample? {
        guard let eq = line.firstIndex(of: "=") else { return nil }
        let k = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
        let v = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
        switch k {
        case "frame": cur.frame = Int(v) ?? cur.frame
        case "fps": cur.fps = Double(v) ?? 0
        case "bitrate": cur.bitrateKbps = Double(v.replacingOccurrences(of: "kbits/s", with: "")) ?? cur.bitrateKbps
        case "total_size": cur.totalSize = Int64(v) ?? cur.totalSize
        case "out_time_us", "out_time_ms": // both are microseconds in ffmpeg (the _ms name is a known misnomer)
            if let us = Double(v) { cur.outTimeSeconds = us / 1_000_000 }
        case "speed": cur.speed = Double(v.replacingOccurrences(of: "x", with: "")) ?? cur.speed
        case "progress":
            cur.ended = (v == "end")
            let s = cur
            return s
        default: break
        }
        return nil
    }
}

public final class EncodeJob {
    public let plan: EncodePlan
    public let finalPath: String
    public let partPath: String
    private var process: Process?
    private(set) public var cancelled = false

    public var onProgress: ((ProgressSample) -> Void)?
    public var onLog: ((String) -> Void)?

    /// When true, an existing output is kept untouched until the new one is complete, then swapped in
    /// (used by the "retry tighter" pass after an over-target result). Cancel or failure leave the old file.
    public let replaceExisting: Bool

    public init(plan: EncodePlan, source: String, replaceExisting: Bool = false) {
        self.replaceExisting = replaceExisting
        self.plan = plan
        self.finalPath = plan.options.format.outputPath(forSource: source)
        self.partPath = finalPath + ".part"
    }

    /// Blocks until done. Throws on failure. Writes to `.part`, renames on success, deletes it on cancel/failure.
    public func run() throws {
        let ffmpeg = try Tools.locate("ffmpeg")
        // The plan was built with a placeholder output; rewrite the last argument.
        var args = plan.ffmpegArgs
        args[args.count - 1] = partPath
        if !replaceExisting && FileManager.default.fileExists(atPath: finalPath) {
            throw LofyError.encodeFailed("Output already exists, refusing to overwrite: \(finalPath)")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        process = p

        let lock = NSLock()
        var parser = ProgressParser()
        var outBuf = Data(), errBuf = Data()
        var lastErr: [String] = []

        func drain(_ buf: inout Data, _ chunk: Data, _ handle: (String) -> Void) {
            buf.append(chunk)
            while let nl = buf.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                let line = String(decoding: buf[buf.startIndex..<nl], as: UTF8.self)
                buf.removeSubrange(buf.startIndex...nl)
                if !line.isEmpty { handle(line) }
            }
        }
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            lock.lock(); defer { lock.unlock() }
            drain(&outBuf, d) { line in
                if let s = parser.feed(line: line) { self?.onProgress?(s) }
            }
        }
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            lock.lock(); defer { lock.unlock() }
            drain(&errBuf, d) { line in
                lastErr.append(line); if lastErr.count > 40 { lastErr.removeFirst() }
                self?.onLog?(line)
            }
        }

        // Keep the Mac awake while encoding.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                             reason: "Lofy This! encoding")
        defer { ProcessInfo.processInfo.endActivity(activity) }

        try p.run()
        if plan.options.power == .half { Self.lowerPriority(pid: p.processIdentifier) }
        p.waitUntilExit()
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil

        if cancelled {
            try? FileManager.default.removeItem(atPath: partPath)
            throw LofyError.encodeFailed("Cancelled")
        }
        guard p.terminationStatus == 0 else {
            try? FileManager.default.removeItem(atPath: partPath)
            throw LofyError.encodeFailed("exit \(p.terminationStatus)\n" + lastErr.suffix(8).joined(separator: "\n"))
        }
        if FileManager.default.fileExists(atPath: finalPath) {
            _ = try FileManager.default.replaceItemAt(URL(fileURLWithPath: finalPath), withItemAt: URL(fileURLWithPath: partPath))
        } else {
            try FileManager.default.moveItem(atPath: partPath, toPath: finalPath)
        }
    }

    public func cancel() {
        cancelled = true
        process?.terminate()
    }

    /// Half mode: also lower the scheduling priority (nice). We do NOT use background QoS (taskpolicy -b):
    /// on Apple Silicon it pins threads to efficiency cores and throughput collapses (to be measured).
    private static func lowerPriority(pid: Int32) {
        setpriority(PRIO_PROCESS, id_t(pid), 10)
    }
}
