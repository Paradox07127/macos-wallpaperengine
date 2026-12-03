import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import SwiftUI
import Testing

@Suite("StatusCapsule — pure health/thermal mapping")
struct StatusCapsuleTests {
    @Test("Serious and critical heat still win over memory pressure")
    func heatWinsOverMemoryPressure() {
        #expect(StatusCapsuleModel.health(cpuPercent: 10, memoryFraction: 0.4, memoryPressure: .critical, thermal: .serious) == .thermalSerious)
        #expect(StatusCapsuleModel.health(cpuPercent: 10, memoryFraction: 0.4, memoryPressure: .critical, thermal: .critical) == .thermalCritical)
    }

    // MARK: The sentence beside the headline

    private static let appFootprint: UInt64 = 1_288_490_189

    private static func note(
        cpu: Double, memory: Double, pressure: SystemMemoryPressureLevel = .normal, thermal: ProcessInfo.ThermalState = .nominal
    ) -> StatusCapsuleNote {
        StatusCapsuleModel.note(
            cpuPercent: cpu, memoryFraction: memory, memoryPressure: pressure, thermal: thermal,
            appCPUPercent: 3, appMemoryBytes: appFootprint
        )
    }

    @Test("Before the first reading neither the headline nor the note claims the system is normal")
    func noReadingsIsNotCalledNormal() {
        let health = StatusCapsuleModel.health(cpuPercent: 0, memoryFraction: 0, memoryPressure: .normal, thermal: .nominal)
        #expect(StatusCapsuleModel.headlineKey(for: health) != "System Normal")
        #expect(Self.note(cpu: 0, memory: 0) == .waitingForReadings)
        #expect(Self.note(cpu: 0, memory: 0, pressure: .critical) == .waitingForReadings)
        #expect(Self.note(cpu: 10, memory: 0.1) == .normal, "control: real low readings are normal")
    }
}
