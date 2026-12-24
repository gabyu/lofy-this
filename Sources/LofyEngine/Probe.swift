import Foundation

public struct VideoInfo {
    public var codec: String
    public var width: Int
    public var height: Int
    public var fps: Double
    public var isHDR: Bool
    public var pixFmt: String
    public var colorTransfer: String
    /// Stream index in the container (needed to tell its packets apart from audio and subtitles).
    public var index: Int = 0
}

public struct AudioInfo {
    public var index: Int
    public var codec: String
    public var channels: Int
    public var sampleRate: Int
    public var bitrateKbps: Double?
    public var language: String?
}

public struct SubtitleInfo {
    public var index: Int
    public var codec: String
    public var language: String?
    /// PGS / VobSub / DVB: bitmap subtitles that MP4 cannot hold.
    public var isImage: Bool { ["hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle", "xsub"].contains(codec) }
}

public struct ProbeResult {
    public var path: String
    public var container: String
    public var durationSeconds: Double
    public var sizeBytes: Int64
    public var video: VideoInfo
    public var audio: [AudioInfo]
    public var subtitles: [SubtitleInfo]
    public var chapterCount: Int
    public var rawJSON: String
    public var isMP4Family: Bool { container.contains("mp4") || container.contains("mov") }
}

public enum LofyError: Error, CustomStringConvertible {
    case toolMissing(String)
    case probeFailed(String)
    case encodeFailed(String)
    public var description: String {
        switch self {
        case .toolMissing(let s): return "Tool missing: \(s). Install with: brew install ffmpeg"
        case .probeFailed(let s): return "ffprobe failed: \(s)"
        case .encodeFailed(let s): return "ffmpeg failed: \(s)"
        }
    }
}

public enum Tools {
    /// Finds ffmpeg/ffprobe: Homebrew (Apple Silicon, Intel), then PATH.
    public static func locate(_ name: String) throws -> String {
        let candidates = ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"]
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) { return c }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in path.split(separator: ":") {
            let c = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: c) { return c }
        }
        throw LofyError.toolMissing(name)
    }

    /// Runs a short-lived tool to completion and returns stdout.
    static func run(_ exe: String, _ args: [String]) throws -> (out: Data, err: String, status: Int32) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let o = Pipe(), e = Pipe()
        p.standardOutput = o
        p.standardError = e
        try p.run()
        // Drain both pipes before waiting, otherwise large output deadlocks.
        var errData = Data()
        let g = DispatchGroup()
        g.enter()
        DispatchQueue.global().async { errData = e.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        let out = o.fileHandleForReading.readDataToEndOfFile()
        g.wait()
        p.waitUntilExit()
        return (out, String(decoding: errData, as: UTF8.self), p.terminationStatus)
    }
}

public enum Prober {
    public static func probe(_ path: String) throws -> ProbeResult {
        let ffprobe = try Tools.locate("ffprobe")
        let r = try Tools.run(ffprobe, ["-v", "error", "-show_format", "-show_streams", "-show_chapters", "-of", "json", path])
        guard r.status == 0 else { throw LofyError.probeFailed(r.err) }
        guard let root = try JSONSerialization.jsonObject(with: r.out) as? [String: Any],
              let format = root["format"] as? [String: Any],
              let streams = root["streams"] as? [[String: Any]]
        else { throw LofyError.probeFailed("unreadable JSON") }

        func num(_ v: Any?) -> Double? {
            if let d = v as? Double { return d }
            if let s = v as? String { return Double(s) }
            if let i = v as? Int { return Double(i) }
            return nil
        }
        func fps(_ s: String?) -> Double {
            guard let s = s else { return 0 }
            let parts = s.split(separator: "/").compactMap { Double($0) }
            return parts.count == 2 && parts[1] != 0 ? parts[0] / parts[1] : (parts.first ?? 0)
        }

        var video: VideoInfo?
        var audio: [AudioInfo] = []
        var subs: [SubtitleInfo] = []
        for s in streams {
            let idx = s["index"] as? Int ?? 0
            let codec = s["codec_name"] as? String ?? "unknown"
            let lang = (s["tags"] as? [String: Any])?["language"] as? String
            switch s["codec_type"] as? String {
            case "video":
                // Skip cover art (attached pictures).
                if (s["disposition"] as? [String: Any])?["attached_pic"] as? Int == 1 { continue }
                if video != nil { continue }
                let trc = s["color_transfer"] as? String ?? ""
                video = VideoInfo(codec: codec,
                                  width: s["width"] as? Int ?? 0,
                                  height: s["height"] as? Int ?? 0,
                                  fps: fps(s["avg_frame_rate"] as? String),
                                  isHDR: trc == "smpte2084" || trc == "arib-std-b67",
                                  pixFmt: s["pix_fmt"] as? String ?? "",
                                  colorTransfer: trc,
                                  index: idx)
            case "audio":
                audio.append(AudioInfo(index: idx, codec: codec,
                                       channels: s["channels"] as? Int ?? 2,
                                       sampleRate: Int(num(s["sample_rate"]) ?? 48000),
                                       bitrateKbps: num(s["bit_rate"]).map { $0 / 1000 },
                                       language: lang))
            case "subtitle":
                subs.append(SubtitleInfo(index: idx, codec: codec, language: lang))
            default: break
            }
        }
        guard let v = video else { throw LofyError.probeFailed("no video stream") }
        let json = String(decoding: r.out, as: UTF8.self)
        return ProbeResult(path: path,
                           container: format["format_name"] as? String ?? "",
                           durationSeconds: num(format["duration"]) ?? 0,
                           sizeBytes: Int64(num(format["size"]) ?? 0),
                           video: v, audio: audio, subtitles: subs,
                           chapterCount: (root["chapters"] as? [Any])?.count ?? 0,
                           rawJSON: json)
    }
}
