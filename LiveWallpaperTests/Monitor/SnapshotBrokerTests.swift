import Testing
@testable import LiveWallpaper

@Suite("Monitor snapshot broker")
struct SnapshotBrokerTests {
    private func snapshot(cpu: Double) -> MonitorSnapshot {
        MonitorSnapshot(system: MonitorSystemSnapshot(cpuTotal: cpu))
    }

    @Test("Concurrent publishes and reads stay safe")
    func concurrentPublishAndRead() async {
        let broker = SnapshotBroker()

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for index in 0..<1000 {
                    broker.publish(self.snapshot(cpu: Double(index % 100) / 100))
                }
            }
            group.addTask {
                var cursor: UInt64 = 0
                for _ in 0..<1000 {
                    if let result = broker.latest(after: cursor) {
                        cursor = result.generation
                    }
                }
            }
        }

        #expect(broker.currentGeneration == 1000)
        #expect(broker.latest(after: 0)?.generation == 1000)
    }
}
