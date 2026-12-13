import Darwin

enum ProcessTable {
    /// `proc_listallpids` returns the number of PIDs written, not a byte count — dividing by the element stride would examine only a quarter of the process table.
    static func allPIDs() -> [Int32] {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return [] }
        // Head-room so a process spawned between the two calls cannot truncate us.
        var pids = [Int32](repeating: 0, count: Int(capacity) + 64)
        let written = proc_listallpids(&pids, Int32(pids.count) * Int32(MemoryLayout<Int32>.stride))
        guard written > 0 else { return [] }
        return pids.prefix(min(Int(written), pids.count)).filter { $0 > 0 }
    }
}
