import Foundation

public enum SizeVerdict: Equatable {
    case under(slack: Double)     // fraction of the target left unused, 0.04 = 4% under
    case over(excess: Double)     // fraction over the target, 0.04 = 4% over
}

/// The size promise: the file ends up at or under the target. Rate caps only get close, so the result is checked.
public enum SizeGuard {
    public static func verdict(actual: Int64, target: Int64) -> SizeVerdict {
        guard target > 0 else { return .under(slack: 0) }
        let r = Double(actual) / Double(target)
        return actual <= target ? .under(slack: 1 - r) : .over(excess: r - 1)
    }

    /// Safety margin for a second, tighter encode, from the overshoot of the first one.
    /// Scales the whole budget by target/actual, with 3% extra room (audio and container do not shrink with the cap,
    /// so scaling everything slightly under-corrects). nil if the target cannot be reached by tightening alone.
    public static func retryMargin(actual: Int64, target: Int64, previousMargin: Double) -> Double? {
        guard actual > target, target > 0 else { return nil }
        let r = Double(actual) / Double(target)
        let m = 1 - (1 - previousMargin) / r * 0.97
        return m > 0.6 ? nil : max(m, previousMargin)
    }
}
