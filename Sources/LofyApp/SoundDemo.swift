import Foundation
import LofyEngine

/// Offline render of the sound for listening tests, with no UI:
/// `LofyApp --render-sound <media file> <duck|crush|pump> <pressure 0...1> <out.wav> [start seconds] [length seconds]`
/// Plays the film's audio through the same grain pipeline at 1x speed.
enum SoundDemo {
    static func render(input: String, character: SoundCharacter, pressure: Double, out: String, start: Double, seconds: Double) {
        guard let ffmpeg = try? Tools.locate("ffmpeg") else { print("ffmpeg not found"); return }
        let raw = NSTemporaryDirectory() + "lofy-demo-\(UUID().uuidString).raw"
        defer { try? FileManager.default.removeItem(atPath: raw) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = ["-v", "error", "-nostdin", "-y", "-ss", "\(start)", "-t", "\(seconds)", "-i", input, "-vn", "-map", "0:a:0",
                       "-ac", "2", "-ar", "\(SoundDSP.previewRate)", "-f", "s16le", raw]
        try? p.run(); p.waitUntilExit()
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: raw)), d.count > 4 else { print("no audio extracted"); return }
        var s16 = [Int16](repeating: 0, count: d.count / 2)
        d.withUnsafeBytes { r in let b = r.bindMemory(to: Int16.self); for i in 0..<s16.count { s16[i] = Int16(littleEndian: b[i]) } }

        let frames = s16.count / 2
        let grainF = Int(SoundDSP.grainSeconds * Double(SoundDSP.previewRate))
        let hopF = Int(SoundDSP.hopSeconds * Double(SoundDSP.previewRate))
        var L = [Float](repeating: 0, count: frames * 4 + grainF * 4 + SoundDSP.outRate * 2), R = L   // + 2 s for the tail
        var pos = 0
        while pos + grainF <= frames {
            let g = SoundDSP.grain(stereo: Array(s16[(pos * 2)..<((pos + grainF) * 2)]), character: character, pressure: pressure)
            let o = pos * 4
            for i in 0..<g.left.count { L[o + i] += g.left[i]; R[o + i] += g.right[i] }
            pos += hopF
        }
        // the room, as in the app (continuous, applied to the overlapped grains)
        let reverb = StereoReverb(wet: SoundDSP.params(character, pressure: 0).reverbWet)
        let wet = Float(SoundDSP.params(character, pressure: 0).reverbWet)
        for i in 0..<L.count { reverb.process(&L[i], &R[i], wet: wet) }
        // same default volume as the app, so the demo is as loud as the real thing
        let gain: Float = 0.5
        var w = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { w.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { w.append(contentsOf: $0) } }
        let n = L.count
        w.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + n * 4))
        w.append("WAVEfmt ".data(using: .ascii)!); u32(16); u16(1); u16(2)
        u32(UInt32(SoundDSP.outRate)); u32(UInt32(SoundDSP.outRate * 4)); u16(4); u16(16)
        w.append("data".data(using: .ascii)!); u32(UInt32(n * 4))
        for i in 0..<n {
            u16(UInt16(bitPattern: Int16(max(-1, min(1, L[i] * gain)) * 32767)))
            u16(UInt16(bitPattern: Int16(max(-1, min(1, R[i] * gain)) * 32767)))
        }
        try? w.write(to: URL(fileURLWithPath: out))
        print("wrote \(out): \(character.rawValue) pressure \(pressure), \(String(format: "%.1f", Double(n) / Double(SoundDSP.outRate))) s")
    }
}
