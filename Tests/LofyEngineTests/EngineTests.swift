import XCTest
@testable import LofyEngine

final class EngineTests: XCTestCase {
    func testProgressParser() {
        var p = ProgressParser()
        let lines = ["frame=240", "fps=48.5", "bitrate=1234.5kbits/s", "total_size=1000000",
                     "out_time_us=10000000", "speed=2.5x"]
        for l in lines { XCTAssertNil(p.feed(line: l)) }
        let s = p.feed(line: "progress=continue")
        XCTAssertEqual(s?.frame, 240)
        XCTAssertEqual(s?.outTimeSeconds ?? 0, 10, accuracy: 0.001)
        XCTAssertEqual(s?.speed ?? 0, 2.5, accuracy: 0.001)
        XCTAssertEqual(s?.ended, false)
        XCTAssertEqual(p.feed(line: "progress=end")?.ended, true)
    }

    func testBudgetTwoHourFilm() {
        let v = VideoInfo(codec: "h264", width: 1920, height: 1080, fps: 24, isHDR: false, pixFmt: "yuv420p", colorTransfer: "")
        let probe = ProbeResult(path: "x.mkv", container: "matroska", durationSeconds: 7200, sizeBytes: 5_000_000_000,
                                video: v, audio: [AudioInfo(index: 1, codec: "ac3", channels: 2, sampleRate: 48000, bitrateKbps: 192, language: nil)],
                                subtitles: [], chapterCount: 0, rawJSON: "")
        let plan = Planner.plan(probe: probe, options: EncodeOptions(format: .h265), output: "o")
        // 2.0 GB over 2 h is roughly 2.0 Mbps total
        XCTAssertGreaterThan(plan.videoKbps, 1500)
        XCTAssertLessThan(plan.videoKbps, 2200)
    }

    /// Regression: this froze the app. Boundaries that are exact multiples of the slice length must terminate and conserve bytes.
    func testSliceDistributionTerminatesAndConserves() {
        for dur in [10.0, 60.0, 2423.7, 7200.0, 9972.0] {
            let slice = dur / 432
            var out = [Double](repeating: 0, count: 432)
            var t = 0.0
            var total = 0.0
            // ticks of 0.5 s, plus ticks landing exactly on slice boundaries, plus one tick past the end
            while t < dur {
                let next = min(dur + 0.4, t + 0.5)
                SliceWeights.distribute(&out, deltaBytes: 1000, from: t, to: next, sliceSeconds: slice)
                total += 1000; t = next
            }
            for k in 0..<432 {
                let a = Double(k) * slice, b = Double(k + 1) * slice
                SliceWeights.distribute(&out, deltaBytes: 10, from: a, to: b, sliceSeconds: slice)
                total += 10
            }
            XCTAssertEqual(out.reduce(0, +), total, accuracy: 0.001, "bytes lost for duration \(dur)")
        }
    }

    // MARK: sound DSP

    private func tone(_ freqs: [Double], seconds: Double = 0.44) -> [Int16] {
        let n = Int(seconds * 11025)
        var out = [Int16](repeating: 0, count: n * 2)
        for i in 0..<n {
            let t = Double(i) / 11025
            let v = freqs.reduce(0.0) { $0 + sin(2 * Double.pi * $1 * t) } / Double(freqs.count) * 0.5
            out[i * 2] = Int16(v * 32767); out[i * 2 + 1] = Int16(v * 32767)
        }
        return out
    }

    /// Single-bin DFT magnitude (Goertzel-like, direct) at `freq` Hz for a 44.1 kHz signal.
    private func magnitude(_ x: [Float], _ freq: Double) -> Double {
        var re = 0.0, im = 0.0
        for (i, v) in x.enumerated() {
            let a = 2 * Double.pi * freq * Double(i) / 44100
            re += Double(v) * cos(a); im -= Double(v) * sin(a)
        }
        return (re * re + im * im).squareRoot() / Double(x.count)
    }

    func testGrainIsFiniteBoundedAndWindowed() {
        for c in SoundCharacter.allCases {
            for p in [0.0, 0.5, 1.0] {
                let g = SoundDSP.grain(stereo: tone([300, 900, 2500]), character: c, pressure: p)
                XCTAssertEqual(g.left.count, Int(0.44 * 11025) * 4)
                XCTAssertTrue(g.left.allSatisfy { $0.isFinite && abs($0) <= 1 }, "\(c) p=\(p)")
                XCTAssertLessThan(abs(g.left.first!), 0.001)     // window: starts and ends at zero (no clicks)
                XCTAssertLessThan(abs(g.left.last!), 0.001)
            }
        }
    }

    func testDuckHasNoHarshHighs() {
        let g = SoundDSP.grain(stereo: tone([400, 4000]), character: .duck, pressure: 0.0)
        let low = magnitude(g.left, 400), high = magnitude(g.left, 4000)
        XCTAssertGreaterThan(low, 0)
        XCTAssertLessThan(high / low, 0.1, "4 kHz must be strongly attenuated")
    }

    func testPumpGetsQuieterUnderPressure() {
        func rms(_ p: Double) -> Double {
            let g = SoundDSP.grain(stereo: tone([300, 700]), character: .pump, pressure: p)
            return (g.left.reduce(0.0) { $0 + Double($1 * $1) } / Double(g.left.count)).squareRoot()
        }
        XCTAssertLessThan(rms(1.0), rms(0.0) * 0.8)
    }

    func testWallIsDeepAndMuffled() {
        let g = SoundDSP.grain(stereo: tone([100, 2000]), character: .wall, pressure: 0.0)
        let low = magnitude(g.left, 100), high = magnitude(g.left, 2000)
        XCTAssertGreaterThan(low, 0)
        XCTAssertLessThan(high / low, 0.02, "2 kHz must be almost gone")
    }

    func testReverbRingsOnAndIsStable() {
        let rv = StereoReverb(wet: 0.4)
        var energyEarly = 0.0, energyLate = 0.0, peak: Float = 0
        for i in 0..<(44100 * 8) {
            var l: Float = i == 0 ? 1 : 0, r: Float = l
            rv.process(&l, &r, wet: 0.4)
            peak = max(peak, abs(l), abs(r))
            XCTAssertTrue(l.isFinite && r.isFinite)
            if i > 22050 && i < 44100 { energyEarly += Double(l * l) }      // 0.5 to 1 s after the impulse
            if i > 44100 * 6 { energyLate += Double(l * l) }                 // 6 s later
        }
        XCTAssertGreaterThan(energyEarly, 0, "there must be a tail")
        XCTAssertLessThan(energyLate, energyEarly, "and it must decay")
        XCTAssertLessThan(peak, 3)
    }

    func testReverbDryIsTransparent() {
        let rv = StereoReverb(wet: 0)
        var l: Float = 0.5, r: Float = -0.25
        rv.process(&l, &r, wet: 0)
        XCTAssertEqual(l, 0.5, accuracy: 1e-6); XCTAssertEqual(r, -0.25, accuracy: 1e-6)
    }

    func testOutputNamesDoNotCollide() {
        let src = "/films/My Movie.mkv"
        let names = OutputFormat.allCases.map { $0.outputPath(forSource: src) }
        XCTAssertEqual(Set(names).count, 3, "each format needs its own file name")
        XCTAssertEqual(OutputFormat.h264.outputPath(forSource: src), "/films/My Movie.lofy.mp4")
        XCTAssertEqual(OutputFormat.h265.outputPath(forSource: src), "/films/My Movie.lofy.h265.mkv")
        XCTAssertEqual(OutputFormat.av1.outputPath(forSource: src), "/films/My Movie.lofy.av1.mkv")
        XCTAssertEqual(OutputFormat.h264.outputPath(forSource: "/a/b.c.mp4"), "/a/b.c.lofy.mp4")
        for f in OutputFormat.allCases { XCTAssertTrue(f.outputSuffix.hasSuffix("." + f.container)) }
    }

    func testSourceWeightBinning() {
        // 100 s, 10 slices of 10 s. Video is stream 0; stream 1 (audio) is ignored; stream 2 is a subtitle.
        // First video packet has a negative dts (B-frame delay), one pts is N/A.
        var b = SourceWeightBinner(durationSeconds: 100, slices: 10, videoStream: 0, subtitleStreams: [2])
        for l in ["0,0.04,-0.04,1000", "0,0.0,0.0,500", "0,N/A,5.0,250", "0,12.0,12.0,2000", "0,99.9,99.9,300", "0,250.0,250.0,40",
                  "1,3.0,3.0,777", "2,10.0,10.0,60", "2,50.0,50.0,40", "garbage", "0,1.0,1.0,0"] {
            b.feed(line: Substring(l))
        }
        XCTAssertEqual(b.packets, 6)   // audio, subtitle, "garbage" and the 0-byte packet are not video packets
        XCTAssertEqual(b.bytes.reduce(0, +), 4090, accuracy: 0.001)
        XCTAssertEqual(b.bytes[0], 1750, accuracy: 0.001)
        XCTAssertEqual(b.bytes[1], 2000, accuracy: 0.001)
        XCTAssertEqual(b.bytes[9], 340, accuracy: 0.001, "late and out-of-range packets clamp to the last slice")
        XCTAssertEqual(b.subtitleBytes[2] ?? 0, 100, accuracy: 0.001)
    }

    // MARK: size guard

    private func filmProbe(subs: [SubtitleInfo] = []) -> ProbeResult {
        let v = VideoInfo(codec: "h264", width: 1920, height: 1080, fps: 24, isHDR: false, pixFmt: "yuv420p", colorTransfer: "")
        return ProbeResult(path: "x.mkv", container: "matroska", durationSeconds: 7200, sizeBytes: 20_000_000_000,
                           video: v, audio: [AudioInfo(index: 1, codec: "ac3", channels: 6, sampleRate: 48000, bitrateKbps: 640, language: nil)],
                           subtitles: subs, chapterCount: 0, rawJSON: "")
    }

    func testMarginLowersTheCap() {
        let raw = Planner.plan(probe: filmProbe(), options: EncodeOptions(format: .av1, marginOverride: 0), output: "o")
        let def = Planner.plan(probe: filmProbe(), options: EncodeOptions(format: .av1), output: "o")
        XCTAssertEqual(def.marginFraction, OutputFormat.av1.defaultSafetyMargin, accuracy: 1e-9)
        XCTAssertEqual(raw.budgetBytes, 2_000_000_000, accuracy: 1)
        XCTAssertEqual(def.budgetBytes, 2_000_000_000 * (1 - OutputFormat.av1.defaultSafetyMargin), accuracy: 1)
        XCTAssertLessThan(def.videoKbps, raw.videoKbps)
        XCTAssertEqual(def.targetBytes, 2_000_000_000, "the target itself never moves, only the cap")
    }

    func testSubtitlesAreReservedOnlyWhenKept() {
        let text = SubtitleInfo(index: 3, codec: "subrip", language: "eng")
        let pgs = SubtitleInfo(index: 4, codec: "hdmv_pgs_subtitle", language: "eng")
        let measured: [Int: Double] = [3: 200_000, 4: 300_000_000]
        let mkv = Planner.plan(probe: filmProbe(subs: [text, pgs]),
                               options: EncodeOptions(format: .h265, marginOverride: 0, subtitleBytes: measured), output: "o")
        XCTAssertEqual(mkv.subtitleReserveBytes, 300_200_000, accuracy: 1, "MKV keeps both")
        let mp4 = Planner.plan(probe: filmProbe(subs: [text, pgs]),
                               options: EncodeOptions(format: .h264, marginOverride: 0, subtitleBytes: measured), output: "o")
        XCTAssertEqual(mp4.subtitleReserveBytes, 200_000, accuracy: 1, "MP4 drops the image subtitle, so it costs nothing")
        let unknown = Planner.plan(probe: filmProbe(subs: [text]), options: EncodeOptions(format: .h265), output: "o")
        XCTAssertTrue(unknown.warnings.contains { $0.contains("Subtitle size not measured") })
        let sampled = Planner.plan(probe: filmProbe(subs: [pgs]),
                                   options: EncodeOptions(format: .h265, sampleDuration: 720, marginOverride: 0, subtitleBytes: measured), output: "o")
        XCTAssertEqual(sampled.subtitleReserveBytes, 30_000_000, accuracy: 1, "a 10% trimmed run carries 10% of the subtitles")
    }

    func testVerdictAndRetryMargin() {
        if case .under(let s) = SizeGuard.verdict(actual: 1_900, target: 2_000) { XCTAssertEqual(s, 0.05, accuracy: 1e-9) } else { XCTFail() }
        if case .under(let s) = SizeGuard.verdict(actual: 2_000, target: 2_000) { XCTAssertEqual(s, 0, accuracy: 1e-9) } else { XCTFail() }
        if case .over(let e) = SizeGuard.verdict(actual: 2_200, target: 2_000) { XCTAssertEqual(e, 0.1, accuracy: 1e-9) } else { XCTFail() }
        XCTAssertNil(SizeGuard.retryMargin(actual: 1_900, target: 2_000, previousMargin: 0.03), "no retry when already under")
        // 10% over with a 3% margin: the new budget must be below the old one by at least the overshoot.
        let m = SizeGuard.retryMargin(actual: 2_200, target: 2_000, previousMargin: 0.03)!
        XCTAssertGreaterThan(m, 0.03)
        XCTAssertLessThanOrEqual((1 - m), (1 - 0.03) / 1.10, "new budget scaled down by at least the overshoot")
        XCTAssertNil(SizeGuard.retryMargin(actual: 6_000, target: 2_000, previousMargin: 0.03), "3x over cannot be fixed by tightening")
    }

    func testTargetFollowsDuration() {
        XCTAssertEqual(OutputFormat.h264.targetBytes(forDuration: 7200), 2_500_000_000)
        XCTAssertEqual(OutputFormat.h264.targetBytes(forDuration: 10800), 3_750_000_000, "3 h film")
        XCTAssertEqual(OutputFormat.h265.targetBytes(forDuration: 3600), 1_000_000_000)
        var p = filmProbe(); p.durationSeconds = 9000
        XCTAssertEqual(Planner.plan(probe: p, options: EncodeOptions(format: .h264), output: "o").targetBytes, 3_125_000_000)
    }

    func testLargePicturesAreReducedTo1080p() {
        func size(_ w: Int, _ h: Int) -> String { let s = Planner.fitted(width: w, height: h); return "\(s.0)x\(s.1)" }
        XCTAssertEqual(size(3840, 2160), "1920x1080")
        XCTAssertEqual(size(3840, 1600), "1920x800", "cinema 4K keeps its shape")
        XCTAssertEqual(size(2048, 1080), "1920x1012", "2K")
        XCTAssertEqual(size(2560, 1440), "1920x1080")
        XCTAssertEqual(size(1920, 1080), "1920x1080")
        XCTAssertEqual(size(1280, 720), "1280x720", "never enlarged")
        XCTAssertEqual(size(2160, 3840), "1080x1920", "portrait")
        var p = filmProbe()
        XCTAssertFalse(Planner.plan(probe: p, options: EncodeOptions(format: .h265), output: "o").ffmpegArgs.contains("-vf"))
        p.video.width = 3840; p.video.height = 2160
        let plan = Planner.plan(probe: p, options: EncodeOptions(format: .h265), output: "o")
        XCTAssertTrue(plan.ffmpegArgs.contains("-vf"))
        XCTAssertEqual(plan.outputWidth, 1920)
    }

    func testDroppedTracksLeaveMapAndBudget() {
        let subs = [SubtitleInfo(index: 3, codec: "subrip", language: "eng")]
        let all = Planner.plan(probe: filmProbe(subs: subs), options: EncodeOptions(format: .h265, subtitleBytes: [3: 5_000_000]), output: "o")
        let none = Planner.plan(probe: filmProbe(subs: subs),
                                options: EncodeOptions(format: .h265, subtitleBytes: [3: 5_000_000], droppedStreams: [1, 3]), output: "o")
        XCTAssertTrue(all.ffmpegArgs.contains("0:1") && all.ffmpegArgs.contains("0:3"))
        XCTAssertFalse(none.ffmpegArgs.contains("0:1") || none.ffmpegArgs.contains("0:3"))
        XCTAssertEqual(none.audioKbps, 0)
        XCTAssertEqual(none.subtitleReserveBytes, 0)
        XCTAssertGreaterThan(none.videoKbps, all.videoKbps, "freed bits go to the video")
        XCTAssertTrue(none.warnings.contains { $0.contains("silent") })
    }

    /// Regression: an 8 s file gave a 2.4 Gbit/s cap and ffmpeg refused to start ("maxrate out of range").
    func testShortSourceCapStaysInEncoderRange() {
        var p = filmProbe(); p.durationSeconds = 8
        for f in OutputFormat.allCases {
            let plan = Planner.plan(probe: p, options: EncodeOptions(format: f), output: "o")
            XCTAssertLessThanOrEqual(plan.videoKbps, f.maxVideoKbps)
            XCTAssertLessThan(plan.videoKbps * 2 * 1000, Double(Int32.max), "bufsize (twice the cap, in bit/s) must fit 32 bits")
        }
    }
}
