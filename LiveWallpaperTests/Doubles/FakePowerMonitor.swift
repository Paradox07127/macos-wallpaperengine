import Combine
import Foundation
import LiveWallpaperCore

@MainActor
final class FakePowerMonitor: PowerMonitoring {
    private let subject: CurrentValueSubject<PowerMonitor.PowerSource, Never>

    init(initialPowerSource: PowerMonitor.PowerSource = .external) {
        subject = CurrentValueSubject(initialPowerSource)
    }

    var powerSourcePublisher: AnyPublisher<PowerMonitor.PowerSource, Never> {
        subject.eraseToAnyPublisher()
    }

    var currentPowerSource: PowerMonitor.PowerSource {
        subject.value
    }

    func send(_ powerSource: PowerMonitor.PowerSource) {
        subject.send(powerSource)
    }

    func refreshPowerStatus() {}
}
