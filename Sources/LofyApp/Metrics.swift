import Foundation
import Darwin

/// Real per-core CPU load (0...1) from the Mach host. First call returns zeros (needs a previous sample).
final class CPUSampler {
    private var prev: [[UInt32]] = []

    func sample() -> [Double] {
        var numCPU: natural_t = 0
        var info: processor_info_array_t?
        var numInfo: mach_msg_type_number_t = 0
        let r = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &numCPU, &info, &numInfo)
        guard r == KERN_SUCCESS, let info = info else { return [] }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(numInfo) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        var cur: [[UInt32]] = []
        let states = Int(CPU_STATE_MAX)
        for i in 0..<Int(numCPU) {
            let b = states * i
            cur.append([UInt32(bitPattern: info[b + Int(CPU_STATE_USER)]),
                        UInt32(bitPattern: info[b + Int(CPU_STATE_SYSTEM)]),
                        UInt32(bitPattern: info[b + Int(CPU_STATE_IDLE)]),
                        UInt32(bitPattern: info[b + Int(CPU_STATE_NICE)])])
        }
        defer { prev = cur }
        guard prev.count == cur.count else { return Array(repeating: 0, count: cur.count) }
        return zip(cur, prev).map { c, p in
            let user = Double(c[0] &- p[0]), sys = Double(c[1] &- p[1])
            let idle = Double(c[2] &- p[2]), nice = Double(c[3] &- p[3])
            let total = user + sys + idle + nice
            return total > 0 ? (user + sys + nice) / total : 0
        }
    }
}

enum Format {
    static func clock(_ s: Double) -> String {
        let t = Int(max(0, s))
        return String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
    }
    static func gb(_ bytes: Double) -> String { String(format: "%.2f", bytes / 1e9) }
    /// With its unit: MB below 1 GB, so the small targets of short videos stay readable.
    static func size(_ bytes: Double) -> String {
        bytes < 1e9 ? String(format: "%.0f MB", bytes / 1e6) : String(format: "%.2f GB", bytes / 1e9)
    }
}
