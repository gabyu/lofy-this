import Foundation
import AVFoundation
import os
import LofyEngine

/// Level meter state (UI thread only). Fast attack, slow release, peak hold with a slower fall.
/// Time-based, so it looks the same at 60 and 120 Hz.
final class LevelMeter {
    var l = 0.0, r = 0.0, pl = 0.0, pr = 0.0
    private var holdL = 0.0, holdR = 0.0, last = 0.0

    /// Amplitude (0...1) to bar position (0...1) on a -48 dB scale.
    static func scale(_ amp: Float) -> Double {
        guard amp > 0.00001 else { return 0 }
        return min(1, max(0, (20 * log10(Double(amp)) + 48) / 48))
    }

    func step(now: Double, rawL: Float, rawR: Float) {
        let dt = last == 0 ? 0.016 : min(0.1, max(0, now - last))
        last = now
        let attack = 1 - exp(-dt / 0.015)
        let tl = Self.scale(rawL), tr = Self.scale(rawR)
        l = tl > l ? l + (tl - l) * attack : max(tl, l - 0.5 * dt)
        r = tr > r ? r + (tr - r) * attack : max(tr, r - 0.5 * dt)
        if l >= pl { pl = l; holdL = now + 0.5 } else if now > holdL { pl = max(l, pl - 0.15 * dt) }
        if r >= pr { pr = r; holdR = now + 0.5 } else if now > holdR { pr = max(r, pr - 0.15 * dt) }
    }
}

private final class Grain {
    let l: [Float], r: [Float]
    var pos = 0
    var done = false
    init(l: [Float], r: [Float]) { self.l = l; self.r = r }
}

/// Plays short, cross-faded, degraded slices of the film's own audio, following the position the encoder has reached.
/// Pipeline: ffmpeg extracts a low-rate stereo preview to a temp file (at low priority); every 0.22 s a 0.44 s grain is read
/// at the current encode position, degraded by SoundDSP (driven by the encoder's pressure), and mixed by an AVAudioSourceNode.
final class SoundEngine {
    let meter = LevelMeter()
    /// Latest peak of what is actually being played (written by the audio thread, read by the meter).
    private(set) var peakL: Float = 0
    private(set) var peakR: Float = 0

    private let engine = AVAudioEngine()
    private var node: AVAudioSourceNode?
    private let grainLock: UnsafeMutablePointer<os_unfair_lock> = {
        let p = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1); p.initialize(to: os_unfair_lock()); return p
    }()
    private var grains: [Grain] = []
    private var targetGain: Float = 0
    private var curGain: Float = 0
    private var targetWet: Float = Float(SoundDSP.params(.wall, pressure: 0).reverbWet)
    private let reverb = StereoReverb(wet: SoundDSP.params(.wall, pressure: 0).reverbWet)

    private let state = NSLock()
    private var volume: Float = 0.5
    private var muted = false
    private var playing = false
    private var character: SoundCharacter = .wall
    private var pos0 = 0.0, posAt = Date(), speed = 1.0, pressureNow = 0.3, pressureSmooth = 0.3

    private let queue = DispatchQueue(label: "lofy.sound", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var extractor: Process?
    private var previewPath: String?
    private var reader: FileHandle?
    private var log: ((String) -> Void)?
    private var grainCount = 0

    private static let frameBytes = 4                       // stereo, 16-bit
    private static let grainFrames = Int(SoundDSP.grainSeconds * Double(SoundDSP.previewRate))

    // MARK: control (main thread)

    func setOutput(volume: Double, muted: Bool) {
        state.lock(); self.volume = Float(volume); self.muted = muted; state.unlock()
        applyGain()
    }

    func setCharacter(_ c: SoundCharacter) {
        state.lock(); character = c; state.unlock()
        let wet = Float(SoundDSP.params(c, pressure: 0).reverbWet)
        os_unfair_lock_lock(grainLock); targetWet = wet; os_unfair_lock_unlock(grainLock)
    }

    func start(source: String, audioIndex: Int, log: @escaping (String) -> Void) {
        self.log = log
        let ffmpeg: String
        do { ffmpeg = try Tools.locate("ffmpeg") } catch { log("sound: ffmpeg not found"); return }
        let path = NSTemporaryDirectory() + "lofy-preview-\(UUID().uuidString).raw"
        previewPath = path
        FileManager.default.createFile(atPath: path, contents: nil)
        reader = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path))

        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = ["-v", "error", "-nostdin", "-y", "-i", source, "-map", "0:\(audioIndex)", "-vn",
                       "-ac", "2", "-ar", "\(SoundDSP.previewRate)", "-f", "s16le", path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] proc in
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
            self?.log?("sound: preview \(proc.terminationStatus == 0 ? "ready" : "stopped") | \(size / 1_000_000) MB temp file")
        }
        do { try p.run() } catch { log("sound: could not extract audio preview: \(error)"); return }
        setpriority(PRIO_PROCESS, id_t(p.processIdentifier), 15)   // never compete with the encoder
        extractor = p
        log("sound: extracting a low-rate stereo preview of audio track #\(audioIndex) (low priority)")

        buildEngineIfNeeded()
        if !engine.isRunning {
            do { try engine.start() } catch { log("sound: audio engine failed to start: \(error)"); return }
        }
        state.lock(); playing = true; pos0 = 0; posAt = Date(); pressureSmooth = 0.3; state.unlock()
        applyGain()

        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.3, repeating: SoundDSP.hopSeconds)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    /// Called on every progress tick with real values.
    func update(outTime: Double, speed: Double, pressure: Double) {
        state.lock(); pos0 = outTime; posAt = Date(); self.speed = max(0, speed); pressureNow = pressure; state.unlock()
    }

    func stop() {
        state.lock(); playing = false; state.unlock()
        applyGain()                                           // fades to silence in about 20 ms
        let p = extractor, path = previewPath
        extractor = nil; previewPath = nil
        queue.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self = self else { return }
            self.timer?.cancel(); self.timer = nil
            p?.terminate()
            try? self.reader?.close(); self.reader = nil
            if let path = path { try? FileManager.default.removeItem(atPath: path) }
            os_unfair_lock_lock(self.grainLock); self.grains.removeAll(); os_unfair_lock_unlock(self.grainLock)
            self.engine.pause()
            DispatchQueue.main.async { self.log?("sound: stopped, temp preview deleted (\(self.grainCount) grains played)") }
        }
    }

    // MARK: internals

    private func applyGain() {
        state.lock()
        let g: Float = (playing && !muted) ? volume : 0
        state.unlock()
        os_unfair_lock_lock(grainLock); targetGain = g; os_unfair_lock_unlock(grainLock)
    }

    private func buildEngineIfNeeded() {
        guard node == nil, let fmt = AVAudioFormat(standardFormatWithSampleRate: Double(SoundDSP.outRate), channels: 2) else { return }
        let n = AVAudioSourceNode(format: fmt) { [unowned self] _, _, frames, abl -> OSStatus in
            self.render(Int(frames), abl); return noErr
        }
        engine.attach(n)
        engine.connect(n, to: engine.mainMixerNode, format: fmt)
        node = n
    }

    /// Audio thread: sums the active grains, applies the (smoothed) master gain, records the peaks for the meters.
    private func render(_ n: Int, _ abl: UnsafeMutablePointer<AudioBufferList>) {
        let list = UnsafeMutableAudioBufferListPointer(abl)
        guard list.count >= 2, let lp = list[0].mData?.assumingMemoryBound(to: Float.self),
              let rp = list[1].mData?.assumingMemoryBound(to: Float.self) else { return }
        for i in 0..<n { lp[i] = 0; rp[i] = 0 }
        os_unfair_lock_lock(grainLock)
        for g in grains where !g.done {
            let count = min(n, g.l.count - g.pos)
            if count > 0 { for i in 0..<count { lp[i] += g.l[g.pos + i]; rp[i] += g.r[g.pos + i] } }
            g.pos += max(0, count)
            if g.pos >= g.l.count { g.done = true }
        }
        let target = targetGain, wet = targetWet
        os_unfair_lock_unlock(grainLock)
        var pl: Float = 0, pr: Float = 0
        for i in 0..<n {
            curGain += (target - curGain) * 0.002
            reverb.process(&lp[i], &rp[i], wet: wet)        // continuous room: the tail rings on between grains
            lp[i] *= curGain; rp[i] *= curGain
            pl = max(pl, abs(lp[i])); pr = max(pr, abs(rp[i]))
        }
        peakL = pl; peakR = pr
    }

    /// Every hop: read a slice of the preview at the extrapolated encode position, degrade it, queue it.
    private func tick() {
        state.lock()
        let isPlaying = playing, c = character
        let t0 = pos0, at = posAt, spd = speed, pr = pressureNow
        pressureSmooth += (pr - pressureSmooth) * 0.35
        let press = pressureSmooth
        state.unlock()
        guard isPlaying, let fh = reader else { return }

        // The encode runs faster or slower than real time: follow its position (extrapolated between ticks).
        var pos = t0 + min(1.5, Date().timeIntervalSince(at)) * spd
        pos = max(0, pos - 0.25 + Double.random(in: -0.03...0.03))   // slightly behind, small jitter avoids combing
        let offset = UInt64(Int(pos * Double(SoundDSP.previewRate)) * Self.frameBytes)
        let want = Self.grainFrames * Self.frameBytes
        guard (try? fh.seek(toOffset: offset)) != nil, let data = try? fh.read(upToCount: want), data.count == want else { return }

        var samples = [Int16](repeating: 0, count: Self.grainFrames * 2)
        data.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            for i in 0..<samples.count { samples[i] = Int16(littleEndian: src[i]) }
        }
        let g = SoundDSP.grain(stereo: samples, character: c, pressure: press)
        os_unfair_lock_lock(grainLock)
        grains.removeAll { $0.done }
        grains.append(Grain(l: g.left, r: g.right))
        os_unfair_lock_unlock(grainLock)
        grainCount += 1
    }
}
