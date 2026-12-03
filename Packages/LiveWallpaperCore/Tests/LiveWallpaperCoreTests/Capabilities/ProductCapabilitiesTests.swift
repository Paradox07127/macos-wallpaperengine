import Foundation
import SwiftUI
import Testing
@testable import LiveWallpaperCore

@Suite("ProductCapabilities (Core SPM)")
struct ProductCapabilitiesTests {
    @Test("Unconfigured capabilities and environment defaults fail closed")
    func unconfiguredCatalogFailsClosed() {
        let capabilities = ProductCapabilities.unconfigured
        let forged = ProductCapabilities(
            sku: .unconfigured,
            enabledFeatures: Set(ProductFeature.allCases)
        )
        let workshopAttempt = capabilities.withWorkshopOnline()
        let catalog = FeatureCatalog.unconfigured
        let environmentCatalog = EnvironmentValues().featureCatalog

        #expect(capabilities.sku == .unconfigured)
        #expect(capabilities.enabledFeatures.isEmpty)
        #expect(WallpaperType.allCases.allSatisfy { !capabilities.canRender($0) })
        #expect(forged.enabledFeatures.isEmpty)
        #expect(workshopAttempt.enabledFeatures.isEmpty)
        #expect(ProductCapabilities.lite.withWorkshopOnline() == .lite)
        #expect(ProductFeature.allCases.allSatisfy { !catalog.isEnabled($0) })
        #expect(environmentCatalog == .unconfigured)
    }

    @Test("Lite catalog renders video + html")
    func liteCatalogWallpaperTypes() {
        let catalog = ProductCapabilities.lite
        #expect(catalog.sku == .lite)
        #expect(catalog.canRender(.video))
        #expect(catalog.canRender(.html))
        #expect(!catalog.canRender(.scene))
    }

    @Test("Pro catalog renders every wallpaper type")
    func proCatalogWallpaperTypes() {
        let catalog = ProductCapabilities.pro
        #expect(catalog.sku == .pro)
        #expect(WallpaperType.allCases.allSatisfy { catalog.canRender($0) })
    }
}
