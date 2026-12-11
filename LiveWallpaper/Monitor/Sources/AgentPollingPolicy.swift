import Foundation

struct AgentPollingPolicy {
    private var quietTicks = 0

    mutating func interval(changed: Bool, working: Bool, catchingUp: Bool = false) -> TimeInterval {
        if catchingUp {
            quietTicks = 0; return 0.25
        }
        if changed {
            quietTicks = 0; return 0.75
        }
        quietTicks = min(quietTicks + 1, 8)
        return working ? min(3, 0.75 * Double(quietTicks + 1)) : min(10, 2 * Double(quietTicks + 1))
    }
}
