import Foundation

public enum SliceWeights {
    /// Spreads `deltaBytes` written between two progress ticks (media time t0...t1, seconds) over the fixed-length
    /// slices they cover. A bounded loop over indices: a while-loop stepping a float cursor froze the UI once,
    /// because at a slice boundary a/slice can round just below an integer and the cursor stops advancing.
    public static func distribute(_ out: inout [Double], deltaBytes: Double, from t0: Double, to t1: Double, sliceSeconds: Double) {
        guard t1 > t0, deltaBytes > 0, !out.isEmpty else { return }
        let slice = max(sliceSeconds, 0.001)
        let last = out.count - 1
        let first = max(0, min(last, Int(t0 / slice)))
        let lastIdx = max(first, min(last, Int(t1 / slice)))
        for idx in first...lastIdx {
            let lo = max(t0, Double(idx) * slice)
            let hi = idx == last ? t1 : min(t1, Double(idx + 1) * slice)
            if hi > lo { out[idx] += deltaBytes * (hi - lo) / (t1 - t0) }
        }
    }
}
