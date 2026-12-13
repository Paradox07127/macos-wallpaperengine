import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Testing

@MainActor
@Suite("Page guide anchors")
struct PageGuideAnchorTests {
    @Test("Every guide step highlights a control the app mounts", arguments: PageGuideContext.allCases)
    func everyStepTargetIsMounted(context: PageGuideContext) throws {
        let mounts = try RepositoryRoot.swiftFiles(under: "LiveWallpaper")
            .filter { $0.lastPathComponent != "OnboardingPageGuide.swift" }
            .map { try String(contentsOf: $0, encoding: .utf8) }
            .joined(separator: "\n")
        let settingsPages = SettingsNavigation.availableItems(capabilities: .pro.withWorkshopOnline()).map(\.destination)
        for (index, step) in context.steps.enumerated() {
            switch step.target {
            case .page:
                continue
            case let .settingsItem(destination):
                #expect(mounts.contains(".pageGuideTarget(.settingsItem("), "Settings sidebar rows no longer mount their guide anchor")
                #expect(settingsPages.contains(destination),
                        Comment(rawValue: "\(context) step \(index + 1) opens \(destination), which the settings sidebar does not list"))
            default:
                let mount = try Regex("\\.pageGuideTarget\\([^\\n]*\\.\(step.target)\\b")
                #expect(mounts.contains(mount),
                        Comment(rawValue: "\(context) step \(index + 1) highlights .\(step.target), which no view mounts"))
            }
        }
    }
}
