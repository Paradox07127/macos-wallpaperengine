import Foundation
import LiveWallpaperCore
import Testing
@testable import LiveWallpaper

@Suite("Bug report body language")
struct BugReporterBodyLanguageTests {
    private static func snapshot(
        displays: [SystemSnapshot.DisplayDescriptor] = [
            SystemSnapshot.DisplayDescriptor(pixelWidth: 3456, pixelHeight: 2234, backingScaleFactor: 2)
        ],
        activeWallpapers: [String] = ["scene"]
    ) -> SystemSnapshot {
        SystemSnapshot(
            appVersion: "0.6.0",
            appBuild: "1",
            sku: .pro,
            macOSVersion: "15.2",
            macOSBuild: "24C101",
            hardwareModel: "Mac17,8",
            chip: "Apple M4 Pro",
            physicalMemoryGiB: 24,
            displays: displays,
            activeWallpapers: activeWallpapers,
            bundleIdentifier: "com.loomscreen.pro",
            localeIdentifier: "zh_CN"
        )
    }

    @Test("Active wallpaper names are scrubbed before they enter the issue body")
    func activeWallpaperNamesAreScrubbed() {
        for form in [BugReporter.IssueForm.english, .simplifiedChinese] {
            let body = BugReporter.formatMarkdown(
                snapshot: Self.snapshot(activeWallpapers: [
                    "file:///Users/alice/Documents/secret-project.html",
                    "Nice Scene ?token=abc123def",
                ]),
                recentLogLines: [],
                extensionProcessLines: [],
                form: form
            )
            #expect(!body.contains("alice"), "\(form) leaked the user name")
            #expect(!body.contains("/Users/"), "\(form) leaked a home path")
            #expect(!body.contains("abc123def"), "\(form) leaked a token")
            #expect(body.contains("Nice Scene"), "\(form) kept the recognizable part")
        }
    }

    @Test("Form choice drives the template name and the body together")
    func formDrivesTemplateAndBody() {
        let chineseForm = BugReporter.issueForm(preference: .simplifiedChinese, systemLocalizations: ["en"])
        #expect(chineseForm.templateName == BugReporter.simplifiedChineseTemplateName)
        #expect(
            BugReporter.formatMarkdown(snapshot: Self.snapshot(), recentLogLines: [], extensionProcessLines: [], form: chineseForm)
                .contains("### 发生了什么？")
        )

        let japaneseForm = BugReporter.issueForm(preference: .japanese, systemLocalizations: ["zh-Hans"])
        #expect(japaneseForm.templateName == BugReporter.englishTemplateName)
        #expect(
            BugReporter.formatMarkdown(snapshot: Self.snapshot(), recentLogLines: [], extensionProcessLines: [], form: japaneseForm)
                .contains("### What happened?")
        )
    }
}
