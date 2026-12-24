import Foundation

/// Bins the video packet sizes of the source into fixed-length time slices (the same 432 slices the console shows).
/// This is the "source weight" curve: real data, read from the container, nothing is decoded.
public struct SourceWeightBinner {
    public private(set) var bytes: [Double]
    /// Bytes of each subtitle stream (stream index -> bytes), so the size budget can reserve room for them.
    public private(set) var subtitleBytes: [Int: Double] = [:]
    public private(set) var packets = 0
    private let sliceSeconds: Double
    private let videoStream: Int
    private let subtitleStreams: Set<Int>
    private var offset: Double?

    public init(durationSeconds: Double, slices: Int, videoStream: Int = 0, subtitleStreams: Set<Int> = []) {
        bytes = [Double](repeating: 0, count: max(1, slices))
        sliceSeconds = max(durationSeconds, 0.001) / Double(max(1, slices))
        self.videoStream = videoStream; self.subtitleStreams = subtitleStreams
        for s in subtitleStreams { subtitleBytes[s] = 0 }
    }

    /// One ffprobe CSV line: `stream_index,pts_time,dts_time,size` (either time may be `N/A`).
    public mutating func feed(line: Substring) {
        let f = line.split(separator: ",", omittingEmptySubsequences: false)
        guard f.count >= 4, let stream = Int(f[0]), let size = Double(f[3]), size > 0 else { return }
        if subtitleStreams.contains(stream) { subtitleBytes[stream, default: 0] += size; return }
        guard stream == videoStream else { return }
        let pts = Double(f[1]), dts = Double(f[2])
        guard let t = pts ?? dts else { return }
        if offset == nil { offset = dts ?? pts }     // first packet = start of the stream
        let idx = max(0, min(bytes.count - 1, Int((t - (offset ?? 0)) / sliceSeconds)))
        bytes[idx] += size
        packets += 1
    }
}

public struct SourceScanResult {
    public var slices: [Double]               // video bytes per slice
    public var subtitleBytes: [Int: Double]   // per subtitle stream
    public var packets: Int
}

/// Reads the packet sizes with ffprobe at the lowest priority, streaming, so a 2 h film never sits in memory.
public final class SourceScanner {
    private let path: String
    private let duration: Double
    private let slices: Int
    private let videoStream: Int
    private let subtitleStreams: Set<Int>
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    public init(path: String, durationSeconds: Double, slices: Int, videoStream: Int, subtitleStreams: [Int]) {
        self.path = path; self.duration = durationSeconds; self.slices = slices
        self.videoStream = videoStream; self.subtitleStreams = Set(subtitleStreams)
    }

    public func cancel() {
        lock.lock(); cancelled = true; let p = process; lock.unlock()
        p?.terminate()
    }

    /// Runs on a background queue; `completion` is called there with the result, or nil if cancelled or failed.
    public func start(completion: @escaping (_ result: SourceScanResult?, _ packets: Int) -> Void) {
        DispatchQueue.global(qos: .utility).async { [self] in
            guard let ffprobe = try? Tools.locate("ffprobe") else { return completion(nil, 0) }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/nice")
            p.arguments = ["-n", "19", ffprobe, "-v", "error",
                           "-show_entries", "packet=stream_index,pts_time,dts_time,size", "-of", "csv=p=0", path]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            lock.lock()
            if cancelled { lock.unlock(); return completion(nil, 0) }
            process = p
            lock.unlock()
            do { try p.run() } catch { return completion(nil, 0) }

            var binner = SourceWeightBinner(durationSeconds: duration, slices: slices, videoStream: videoStream, subtitleStreams: subtitleStreams)
            var carry = ""
            while true {
                let chunk = out.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                carry += String(decoding: chunk, as: UTF8.self)
                var lines = carry.split(separator: "\n", omittingEmptySubsequences: false)
                carry = String(lines.removeLast())
                for l in lines { binner.feed(line: l) }
            }
            if !carry.isEmpty { binner.feed(line: Substring(carry)) }
            p.waitUntilExit()
            lock.lock(); let wasCancelled = cancelled; lock.unlock()
            if wasCancelled || p.terminationStatus != 0 || binner.packets == 0 { completion(nil, binner.packets) }
            else { completion(SourceScanResult(slices: binner.bytes, subtitleBytes: binner.subtitleBytes, packets: binner.packets), binner.packets) }
        }
    }
}
