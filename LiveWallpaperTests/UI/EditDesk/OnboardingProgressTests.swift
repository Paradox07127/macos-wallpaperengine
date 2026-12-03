import Foundation
@testable import LiveWallpaper
import Testing

@MainActor
@Suite("Onboarding progress")
struct OnboardingProgressTests {
    @Test("Legacy true, false and missing are checked once", arguments: [true, false, nil] as [Bool?])
    func migration(legacy: Bool?) throws {
        let stores = try Stores(variant: ".\(String(describing: legacy))")
        defer { stores.remove() }
        if let legacy {
            stores.legacy.set(legacy, forKey: OnboardingProgress.legacyKey)
        }
        #expect(stores.defaults.object(forKey: OnboardingProgress.storageKey) == nil)
        let progress = stores.progress()
        #expect(progress.completed == (legacy == true ? Set(OnboardingProgress.Page.allCases) : []))
        #expect(progress.isFinished == (legacy == true))
        let snapshot = try #require(stores.defaults.dictionary(forKey: OnboardingProgress.storageKey))
        #expect(Set(snapshot.keys) == ["completed", "dismissed", "migratedFromLegacy", "hasPresentedTour"])
        #expect(snapshot["migratedFromLegacy"] as? Bool == true)
        #expect(stores.legacy.object(forKey: OnboardingProgress.legacyKey) as? Bool == legacy)
    }

    @Test("A finished 0.8.0 record stays finished after the tour gains pages", arguments: [false, true])
    func finishedOldRecordStaysFinished(workshopAvailable: Bool) throws {
        let stores = try Stores(variant: ".\(workshopAvailable)")
        defer { stores.remove() }
        stores.defaults.set([
            "completed": ["home"], "dismissed": workshopAvailable ? ["library", "workshop", "overlay"] : ["library", "overlay"],
            "migratedFromLegacy": true,
        ], forKey: OnboardingProgress.storageKey)
        let progress = stores.progress(workshopAvailable: workshopAvailable)
        #expect(progress.isFinished)
        #expect(progress.completed == [.home])
        #expect(stores.progress(workshopAvailable: workshopAvailable).isFinished)
    }

    @Test("Resuming starts at the first unfinished page")
    func resumesUnfinishedPage() throws {
        let stores = try Stores()
        defer { stores.remove() }
        let progress = stores.progress()
        progress.record(.home)
        progress.record(.library)
        let guide = PageGuideSession()
        let router = EditDeskRouter(initialNavigation: nil, initialAddWallpaperRequest: nil, isWorkshopAvailable: { true })
        guide.startTour(progress: progress, router: router)
        #expect(guide.tourPage == .workshop)
        #expect(router.page == .workshop)
        #expect(guide.stepNumber == PageGuideContext.overview.steps.count + PageGuideContext.library.steps.count + 1)
        #expect(!progress.isFinished)
    }

    @MainActor
    private struct Stores {
        let name: String
        let legacyName: String
        let defaults: UserDefaults
        let legacy: UserDefaults

        /// Parameterized tests pass their argument as `variant`: parallel cases must not share a suite.
        init(variant: String = "", function: String = #function) throws {
            let current = try TestScratch.defaultsSuite(prefix: "OnboardingProgressTests\(variant)", function: function)
            let previous = try TestScratch.defaultsSuite(prefix: "OnboardingProgressTests.legacy\(variant)", function: function)
            (name, defaults) = (current.name, current.defaults)
            (legacyName, legacy) = (previous.name, previous.defaults)
        }

        func progress(workshopAvailable: Bool = true) -> OnboardingProgress {
            OnboardingProgress(defaults: defaults, legacyDefaults: legacy, workshopAvailable: workshopAvailable)
        }

        func remove() {
            defaults.removePersistentDomain(forName: name)
            legacy.removePersistentDomain(forName: legacyName)
        }
    }
}
