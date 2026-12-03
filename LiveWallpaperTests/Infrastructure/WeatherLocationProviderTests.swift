import CoreLocation
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@Suite("WeatherLocationProvider: fallback chain", .serialized) @MainActor
struct WeatherLocationProviderFallbackTests {
    @Test("Background weather and migrated sources never ask for first location authorization")
    func backgroundRefreshRequiresExplicitAuthorization() async throws {
        let original = SettingsManager.shared.loadGlobalSettings()
        defer { SettingsManager.shared.saveGlobalSettings(original) }
        let legacy = try JSONDecoder().decode(
            WeatherLocationPreference.self, from: Data(#"{"source":"ipGeolocation"}"#.utf8)
        )
        for preference in [WeatherLocationPreference.default, legacy] {
            var settings = original
            settings.weatherLocation = preference
            SettingsManager.shared.saveGlobalSettings(settings)
            let client = FakeWeatherCoreLocationClient(authorizationStatus: .notDetermined)
            let provider = WeatherLocationProvider(coreLocationClient: client)
            var didResolve = false
            let resolve = Task {
                let value = await provider.resolveCoordinate()
                didResolve = true
                return value
            }
            let resolvedWithoutConsent = await eventually { didResolve }
            #expect(resolvedWithoutConsent)
            // Bound a regression: the old implicit-authorization path would wait forever.
            if !resolvedWithoutConsent {
                resolve.cancel()
            }
            #expect(await resolve.value == .unresolved)
            let service = WeatherReactiveService(locationProvider: provider)
            service.startMonitoring()
            #expect(await eventually { service.locationStatus == .notDetermined })
            service.refresh()
            NotificationCenter.default.post(name: .weatherLocationPreferenceDidChange, object: nil)
            for _ in 0 ..< 10 {
                await Task.yield()
            }
            #expect(client.requestAuthorizationCount == 0)
            #expect(client.requestLocationCount == 0)
            #expect(provider.pendingAuthorizationWaiterCountForTesting == 0)
            #expect(service.locationStatus == .notDetermined)
            #expect(service.lastError == nil)
            service.shutdown()
        }
    }

    @Test("First authorization resumes every waiter into one location request")
    func firstAuthorizationResumesCoalescedLocationRequest() async {
        let original = SettingsManager.shared.loadGlobalSettings()
        defer { SettingsManager.shared.saveGlobalSettings(original) }

        var settings = original
        settings.weatherLocation = WeatherLocationPreference(source: .coreLocation, manual: nil)
        SettingsManager.shared.saveGlobalSettings(settings)

        let client = FakeWeatherCoreLocationClient(authorizationStatus: .notDetermined)
        let provider = WeatherLocationProvider(coreLocationClient: client)
        // Mirrors the Weather settings Grant action, followed by its refresh.
        provider.requestCoreLocationAuthorizationIfNeeded()
        provider.requestCoreLocationAuthorizationIfNeeded() // Double-click stays one request.
        var firstDidResolve = false
        let first = Task {
            let resolution = await provider.resolveCoordinate()
            firstDidResolve = true
            return resolution
        }
        async let second = provider.resolveCoordinate()

        let promptStarted = await eventually { client.requestAuthorizationCount == 1 }
        #expect(promptStarted)
        #expect(client.requestLocationCount == 0)
        #expect(!firstDidResolve)

        client.completeAuthorization(with: .notDetermined)
        await Task.yield()
        #expect(client.requestAuthorizationCount == 1)
        #expect(client.requestLocationCount == 0)
        #expect(!firstDidResolve)

        client.completeAuthorization(with: .authorizedAlways)
        let locationStarted = await eventually { client.requestLocationCount == 1 }
        #expect(locationStarted)
        #expect(client.requestAuthorizationCount == 1)
        // Resuming the authorization waiters does not synchronously park both
        // resolves on the location request; wait for that before completing it.
        let bothParked = await eventually {
            provider.pendingCoreLocationWaiterCountForTesting == 2
        }
        #expect(bothParked)

        let location = CLLocation(latitude: 40.7128, longitude: -74.0060)
        client.complete(with: location)
        let firstResolution = await first.value
        let secondResolution = await second

        #expect(firstResolution.coordinate?.latitude == location.coordinate.latitude)
        #expect(secondResolution == firstResolution)
        #expect(client.requestLocationCount == 1)
    }

    @Test("Denied and restricted authorization never request location")
    func rejectedAuthorizationDoesNotRequestLocation() async {
        let original = SettingsManager.shared.loadGlobalSettings()
        defer { SettingsManager.shared.saveGlobalSettings(original) }

        var settings = original
        settings.weatherLocation = WeatherLocationPreference(source: .coreLocation, manual: nil)
        SettingsManager.shared.saveGlobalSettings(settings)

        for status in [CLAuthorizationStatus.denied, .restricted] {
            let client = FakeWeatherCoreLocationClient(authorizationStatus: .notDetermined)
            let provider = WeatherLocationProvider(coreLocationClient: client)
            provider.requestCoreLocationAuthorizationIfNeeded()
            let resolutionTask = Task { await provider.resolveCoordinate() }

            let promptStarted = await eventually { client.requestAuthorizationCount == 1 }
            #expect(promptStarted)
            client.completeAuthorization(with: status)
            let resolution = await resolutionTask.value

            #expect(resolution.coordinate == nil)
            #expect(resolution.resolvedSource == .coreLocation)
            #expect(resolution.error != nil)
            #expect(resolution.failureKind == .permissionDenied)
            #expect(client.requestLocationCount == 0)
        }
    }

    @Test("Authorization revoked during a location request publishes permission denied")
    func authorizationRevokedDuringLocationRequestIsDenied() async {
        let original = SettingsManager.shared.loadGlobalSettings()
        defer { SettingsManager.shared.saveGlobalSettings(original) }

        var settings = original
        settings.weatherLocation = WeatherLocationPreference(source: .coreLocation, manual: nil)
        SettingsManager.shared.saveGlobalSettings(settings)

        let client = FakeWeatherCoreLocationClient(authorizationStatus: .authorizedAlways)
        let provider = WeatherLocationProvider(coreLocationClient: client)
        let resolutionTask = Task { await provider.resolveCoordinate() }

        let locationStarted = await eventually { client.requestLocationCount == 1 }
        #expect(locationStarted)
        client.completeAuthorization(with: .denied)
        client.complete(with: nil)
        let resolution = await resolutionTask.value

        #expect(resolution.coordinate == nil)
        #expect(resolution.failureKind == .permissionDenied)
        #expect(client.requestLocationCount == 1)
    }

    @Test("Cancelling an authorization waiter cannot create an overlapping generation")
    func cancelledAuthorizationWaiterDoesNotCreateOverlappingGeneration() async {
        let original = SettingsManager.shared.loadGlobalSettings()
        defer { SettingsManager.shared.saveGlobalSettings(original) }

        var settings = original
        settings.weatherLocation = WeatherLocationPreference(source: .coreLocation, manual: nil)
        SettingsManager.shared.saveGlobalSettings(settings)

        let client = FakeWeatherCoreLocationClient(authorizationStatus: .notDetermined)
        let provider = WeatherLocationProvider(coreLocationClient: client)
        provider.requestCoreLocationAuthorizationIfNeeded()
        let cancelled = Task { await provider.resolveCoordinate() }
        let promptStarted = await eventually { client.requestAuthorizationCount == 1 }
        #expect(promptStarted)
        cancelled.cancel()
        let cancelledResolution = await cancelled.value

        async let replacement = provider.resolveCoordinate()
        let replacementParked = await eventually {
            provider.pendingAuthorizationWaiterCountForTesting == 1
        }
        #expect(replacementParked)
        #expect(client.requestAuthorizationCount == 1)

        client.completeAuthorization(with: .authorizedAlways)
        let locationStarted = await eventually { client.requestLocationCount == 1 }
        #expect(locationStarted)
        let location = CLLocation(latitude: 51.5074, longitude: -0.1278)
        client.complete(with: location)

        let replacementResolution = await replacement
        #expect(cancelledResolution.coordinate == nil)
        #expect(replacementResolution.coordinate?.longitude == location.coordinate.longitude)
        #expect(client.requestAuthorizationCount == 1)
        #expect(client.requestLocationCount == 1)
    }

    @Test("Legacy ipGeolocation rawValue migrates to coreLocation on decode")
    func legacyIPGeolocationMigratesToCoreLocation() throws {
        let legacyJSON = Data(#"{"source":"ipGeolocation"}"#.utf8)
        let decoded = try JSONDecoder().decode(WeatherLocationPreference.self, from: legacyJSON)
        #expect(decoded.source == .coreLocation)
    }
}

@MainActor
private final class FakeWeatherCoreLocationClient: WeatherCoreLocationRequesting {
    var lastLocationFailure: Error?
    var authorizationStatus: CLAuthorizationStatus
    var resultHandler: ((CLLocation?) -> Void)?
    var authorizationHandler: ((CLAuthorizationStatus) -> Void)?
    private(set) var requestAuthorizationCount = 0
    private(set) var requestLocationCount = 0

    init(authorizationStatus: CLAuthorizationStatus) {
        self.authorizationStatus = authorizationStatus
    }

    func requestWhenInUseAuthorization() {
        requestAuthorizationCount += 1
    }

    func requestLocation() {
        requestLocationCount += 1
    }

    func complete(with location: CLLocation?) {
        resultHandler?(location)
    }

    func completeAuthorization(with status: CLAuthorizationStatus) {
        authorizationStatus = status
        authorizationHandler?(status)
    }
}

@MainActor
private func eventually(
    attempts: Int = 100,
    _ condition: () -> Bool
) async -> Bool {
    for _ in 0 ..< attempts {
        if condition() {
            return true
        }
        await Task.yield()
    }
    return condition()
}
