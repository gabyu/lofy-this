import Foundation
import AVFoundation

/// The "encoding finished" chord: a soft, slightly strummed major-ninth chord, low and mid frequencies only,
/// gentle attack, long decay, no harsh highs (same character as the sound of compression).
enum Chord {
    static let sampleRate = 44100.0
    static let key = "chordOnDone"

    /// On by default. Toggled from the View menu.
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static func samples() -> [Float] {
        let seconds = 2.4
        let n = Int(sampleRate * seconds)
        // C3 G3 C4 E4 B4: a warm Cmaj7 voicing. Each note starts 35 ms after the previous one.
        let notes: [(freq: Double, gain: Double)] = [(130.81, 1.0), (196.00, 0.8), (261.63, 0.8), (329.63, 0.7), (493.88, 0.45)]
        var out = [Double](repeating: 0, count: n)
        for (k, note) in notes.enumerated() {
            let start = Double(k) * 0.035
            for i in 0..<n {
                let t = Double(i) / sampleRate - start
                if t < 0 { continue }
                let env = (1 - exp(-t / 0.012)) * exp(-t / 0.62)
                let w = 2 * Double.pi * note.freq * t
                let tone = sin(w) + 0.22 * sin(2 * w) * exp(-t / 0.3) + 0.06 * sin(3 * w) * exp(-t / 0.15)
                out[i] += note.gain * env * tone
            }
        }
        // one-pole low-pass (about 2.2 kHz) to keep it soft, then normalise to a modest peak
        let a = 1 - exp(-2 * Double.pi * 2200 / sampleRate)
        var y = 0.0
        for i in 0..<n { y += a * (out[i] - y); out[i] = y }
        let peak = max(out.map { abs($0) }.max() ?? 1, 1e-9)
        let fade = Int(sampleRate * 0.15)
        return out.enumerated().map { i, v in
            var g = 0.32 / peak
            if i > n - fade { g *= Double(n - i) / Double(fade) }   // no click at the end
            return Float(v * g)
        }
    }

    /// For testing without the app: `LofyApp --render-chord out.wav`
    static func writeWAV(to path: String) {
        let s = samples()
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        let bytes = UInt32(s.count * 2)
        d.append("RIFF".data(using: .ascii)!); u32(36 + bytes)
        d.append("WAVEfmt ".data(using: .ascii)!); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate) * 2); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(bytes)
        for v in s { u16(UInt16(bitPattern: Int16(max(-1, min(1, v)) * 32767))) }
        try? d.write(to: URL(fileURLWithPath: path))
    }
}

final class ChordPlayer {
    static let shared = ChordPlayer()
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var wired = false

    func play() {
        let s = Chord.samples()
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: Chord.sampleRate, channels: 1),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(s.count)),
              let ch = buf.floatChannelData else { return }
        buf.frameLength = buf.frameCapacity
        s.withUnsafeBufferPointer { ch[0].update(from: $0.baseAddress!, count: s.count) }
        if !wired {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: fmt)
            wired = true
        }
        if !engine.isRunning { try? engine.start() }
        node.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)
        node.play()
    }
}
