import Foundation

/// The "sound of compression" character. All of them are soft, low and enveloping (no highs, no hiss, no clicks), and all are
/// driven by the same real number: the encoder's pressure (0...1), see AppModel.
public enum SoundCharacter: String, CaseIterable {
    case wall, duck, pump

    public var next: SoundCharacter {
        let a = Self.allCases
        return a[(a.firstIndex(of: self)! + 1) % a.count]
    }
    public var blurb: String {
        switch self {
        case .wall: return "a room next to a night club: deep, muffled and enveloping; more muffled as the encoder works harder"
        case .duck: return "music ducked under a voice: soft and low, with a little room"
        case .pump: return "like duck, but the volume also dips when the encoder works hard"
        }
    }
}

public struct GrainParams: Equatable {
    public var cutoffHz: Double     // low-pass corner
    public var q: Double            // low-pass resonance (a little gives the "boom" of a wall)
    public var sections: Int        // low-pass order: 2 sections = 24 dB/oct, 3 = 36 dB/oct
    public var shelfDB: Double      // low-shelf boost around 110 Hz (the thump through the wall)
    public var holdRateHz: Double   // sample-rate reduction; 44100 = off
    public var bits: Double         // bit depth; 16 = off
    public var makeup: Double       // gain after filtering (filtered audio is quiet)
    public var gain: Double         // extra gain, used by "pump" to duck
    public var reverbWet: Double    // continuous room, applied at playback (StereoReverb)
}

/// Pure DSP, no audio hardware: a "grain" is a short slice of the film's own audio that gets degraded.
/// Input is stereo 16-bit interleaved at 11025 Hz (the temp preview), output is 44100 Hz float, Hann-windowed so that
/// grains overlapped by 50% sum to a constant level.
public enum SoundDSP {
    public static let previewRate = 11025
    public static let outRate = 44100
    public static let grainSeconds = 0.44
    public static let hopSeconds = 0.22

    /// STARTING VALUES, to be tuned by ear.
    public static func params(_ c: SoundCharacter, pressure: Double) -> GrainParams {
        let p = min(1, max(0, pressure))
        switch c {
        case .wall:
            return GrainParams(cutoffHz: 400 - 180 * p, q: 0.9, sections: 3, shelfDB: 6 + 4 * p, holdRateHz: 44100, bits: 16,
                               makeup: 4.0, gain: 1.0, reverbWet: 0.38)
        case .duck:
            return GrainParams(cutoffHz: 900 - 500 * p, q: 0.707, sections: 2, shelfDB: 3, holdRateHz: 44100, bits: 16,
                               makeup: 2.8, gain: 1.0, reverbWet: 0.25)
        case .pump:
            return GrainParams(cutoffHz: 800 - 300 * p, q: 0.707, sections: 2, shelfDB: 3, holdRateHz: 44100, bits: 16,
                               makeup: 2.8, gain: 1.0 - 0.6 * p, reverbWet: 0.25)
        }
    }

    public static func grain(stereo: [Int16], character: SoundCharacter, pressure: Double) -> (left: [Float], right: [Float]) {
        let frames = stereo.count / 2
        guard frames > 1 else { return ([], []) }
        let up = outRate / previewRate
        let n = frames * up
        let prm = params(character, pressure: pressure)
        let hold = max(1, Int((Double(outRate) / prm.holdRateHz).rounded()))
        let q = Float(pow(2.0, prm.bits - 1))
        let makeup = Float(prm.makeup * prm.gain)
        var chans: [[Float]] = [[], []]
        for ch in 0..<2 {
            var out = [Float](repeating: 0, count: n)
            for i in 0..<n {                                   // linear upsample 4x
                let f = i / up, fr = Float(i % up) / Float(up)
                let a = Float(stereo[f * 2 + ch]) / 32768
                let b = Float(stereo[min(f + 1, frames - 1) * 2 + ch]) / 32768
                out[i] = a + (b - a) * fr
            }
            if hold > 1 || prm.bits < 16 {                     // optional coarsening (off in the current characters)
                var held: Float = 0
                for i in 0..<n {
                    if i % hold == 0 { held = out[i] }
                    out[i] = (held * q).rounded() / q
                }
            }
            var lows = (0..<prm.sections).map { _ in Biquad(lowpass: prm.cutoffHz, q: prm.q) }
            var shelf = Biquad(lowShelf: 110, gainDB: prm.shelfDB)
            for i in 0..<n {
                var v = out[i]
                for k in 0..<lows.count { v = lows[k].process(v) }
                v = shelf.process(v)
                out[i] = tanhf(v * makeup)                      // make up the level lost in filtering, soft-limited
            }
            for i in 0..<n {                                   // Hann window
                let w = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n - 1))
                out[i] *= Float(w)
            }
            chans[ch] = out
        }
        return (chans[0], chans[1])
    }
}

/// Freeverb-style room (8 damped combs + 4 all-passes per side, right side detuned for width). Allocation-free after init,
/// so it can run on the audio thread. The tail is kept dark (high damping) to fit the muffled sound.
public final class StereoReverb {
    private struct Comb {
        var buf: [Float]; var idx = 0; var store: Float = 0
        let feedback: Float, damp: Float
        init(size: Int, feedback: Float, damp: Float) { buf = [Float](repeating: 0, count: size); self.feedback = feedback; self.damp = damp }
        mutating func process(_ x: Float) -> Float {
            let out = buf[idx]
            store = out * (1 - damp) + store * damp
            buf[idx] = x + store * feedback
            idx += 1; if idx >= buf.count { idx = 0 }
            return out
        }
    }
    private struct Allpass {
        var buf: [Float]; var idx = 0
        init(size: Int) { buf = [Float](repeating: 0, count: size) }
        mutating func process(_ x: Float) -> Float {
            let b = buf[idx]
            buf[idx] = x + b * 0.5
            idx += 1; if idx >= buf.count { idx = 0 }
            return b - x
        }
    }
    private var combL: [Comb], combR: [Comb], allL: [Allpass], allR: [Allpass]
    private var curWet: Float

    public init(wet: Double) {
        let combs = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617]
        let alls = [556, 441, 341, 225]
        let fb: Float = 0.88, damp: Float = 0.6, spread = 23
        combL = combs.map { Comb(size: $0, feedback: fb, damp: damp) }
        combR = combs.map { Comb(size: $0 + spread, feedback: fb, damp: damp) }
        allL = alls.map { Allpass(size: $0) }
        allR = alls.map { Allpass(size: $0 + spread) }
        curWet = Float(wet)
    }

    /// `wet` is the target mix (0 = dry); it glides to avoid clicks when the character changes.
    public func process(_ l: inout Float, _ r: inout Float, wet: Float) {
        curWet += (wet - curWet) * 0.0005
        let input = (l + r) * 0.015
        var oL: Float = 0, oR: Float = 0
        for i in 0..<8 { oL += combL[i].process(input); oR += combR[i].process(input) }
        for i in 0..<4 { oL = allL[i].process(oL); oR = allR[i].process(oR) }
        let dry = 1 - 0.55 * curWet
        l = l * dry + oL * 3 * curWet
        r = r * dry + oR * 3 * curWet
    }
}

struct Biquad {
    var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
    var z1: Float = 0, z2: Float = 0

    init(lowpass fc: Double, q: Double) {
        let sr = Double(SoundDSP.outRate)
        let w0 = 2 * Double.pi * min(fc, sr / 2.2) / sr
        let alpha = sin(w0) / (2 * q), c = cos(w0)
        let a0 = 1 + alpha
        b0 = Float((1 - c) / 2 / a0); b1 = Float((1 - c) / a0); b2 = b0
        a1 = Float(-2 * c / a0); a2 = Float((1 - alpha) / a0)
    }

    /// RBJ low shelf, slope 1.
    init(lowShelf fc: Double, gainDB: Double) {
        let sr = Double(SoundDSP.outRate)
        let A = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * fc / sr
        let c = cos(w0), s = sin(w0)
        let alpha = s / 2 * 2.0.squareRoot()
        let sq = 2 * A.squareRoot() * alpha
        let a0 = (A + 1) + (A - 1) * c + sq
        b0 = Float(A * ((A + 1) - (A - 1) * c + sq) / a0)
        b1 = Float(2 * A * ((A - 1) - (A + 1) * c) / a0)
        b2 = Float(A * ((A + 1) - (A - 1) * c - sq) / a0)
        a1 = Float(-2 * ((A - 1) + (A + 1) * c) / a0)
        a2 = Float(((A + 1) + (A - 1) * c - sq) / a0)
    }

    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}
