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

    @Test("Markup in a wallpaper title or an extension path reaches the issue body as text")
    func inlineMarkupIsEscaped() {
        let body = BugReporter.formatMarkdown(
            snapshot: Self.snapshot(activeWallpapers: ["[x](y) <img src=z> </details>"]),
            recentLogLines: [],
            extensionProcessLines: ["pid 7 · /a/</details>/b"],
            form: .english
        )
        #expect(!body.contains("<img"), "the title rendered as an image tag")
        #expect(!body.contains("[x]"), "the title rendered as a link")
        #expect(body.components(separatedBy: "</details>").count == 2, "a title or path closed the diagnostics section early")
    }

    @Test("A fully populated body renders every section in order in both languages")
    func populatedBodyFullText() {
        let app = BundleIdentity.productDisplayName
        let render = { (form: BugReporter.IssueForm) in
            BugReporter.formatMarkdown(
                snapshot: Self.snapshot(activeWallpapers: ["scene", "web"]),
                recentLogLines: ["log one", "log two"],
                extensionProcessLines: ["pid 7 · /x"],
                connectorFailureLines: ["connector one"],
                form: form
            )
        }
        #expect(render(.english) == [
            "<details><summary>Diagnostic snapshot — auto-generated, please review before posting</summary>",
            "",
            "- **App**: \(app) 0.6.0 (Build 1) — Pro SKU",
            "- **macOS**: 15.2 (24C101)",
            "- **Hardware**: Mac17,8 · Apple M4 Pro · 24 GB",
            "- **Displays**: 1 connected (3456×2234 @2x)",
            "- **Active wallpapers**: scene, web",
            "- **Locale**: zh_CN",
            "- **Bundle**: `com.loomscreen.pro`",
            "",
            "- **Recent activity — wallpapers applied, then warnings/errors** (last 2):",
            "",
            "```",
            "log one",
            "log two",
            "```",
            "",
            "- **Steam connector failures** (last 1):",
            "",
            "```",
            "connector one",
            "```",
            "",
            "- **System wallpaper extension processes**:",
            "  - pid 7 · /x",
            "",
            "</details>",
            "",
            "",
            "### What happened?",
            "<!-- describe the bug here -->",
            "",
            "### Steps to reproduce",
            "1.&nbsp;",
            "2.&nbsp;",
            "3.&nbsp;",
            "",
            "### Expected vs actual",
            "<!-- what did you expect? what happened instead? -->",
        ].joined(separator: "\n"))
        #expect(render(.simplifiedChinese) == [
            "<details><summary>诊断信息 — 自动生成，提交前请自行过目</summary>",
            "",
            "- **App**：\(app) 0.6.0（Build 1）— Pro 版",
            "- **macOS**：15.2（24C101）",
            "- **硬件**：Mac17,8 · Apple M4 Pro · 24 GB",
            "- **显示器**：1 台（3456×2234 @2x）",
            "- **正在播放的壁纸**：scene、web",
            "- **语言区域**：zh_CN",
            "- **Bundle**：`com.loomscreen.pro`",
            "",
            "- **最近活动 — 先是应用的壁纸，然后是警告 / 错误**（最近 2 条）：",
            "",
            "```",
            "log one",
            "log two",
            "```",
            "",
            "- **Steam 连接器失败**（最近 1 条）：",
            "",
            "```",
            "connector one",
            "```",
            "",
            "- **系统壁纸扩展进程**：",
            "  - pid 7 · /x",
            "",
            "</details>",
            "",
            "",
            "### 发生了什么？",
            "<!-- 在这里描述问题 -->",
            "",
            "### 复现步骤",
            "1.&nbsp;",
            "2.&nbsp;",
            "3.&nbsp;",
            "",
            "### 期望结果 vs 实际结果",
            "<!-- 你本来期待看到什么？实际看到的又是什么？ -->",
        ].joined(separator: "\n"))
    }

    @Test("An empty body keeps its placeholders and drops the optional sections in both languages")
    func emptyBodyFullText() {
        let app = BundleIdentity.productDisplayName
        let render = { (form: BugReporter.IssueForm) in
            BugReporter.formatMarkdown(
                snapshot: Self.snapshot(displays: [], activeWallpapers: []),
                recentLogLines: [], extensionProcessLines: [], form: form
            )
        }
        #expect(render(.english) == [
            "<details><summary>Diagnostic snapshot — auto-generated, please review before posting</summary>",
            "",
            "- **App**: \(app) 0.6.0 (Build 1) — Pro SKU",
            "- **macOS**: 15.2 (24C101)",
            "- **Hardware**: Mac17,8 · Apple M4 Pro · 24 GB",
            "- **Displays**: (none detected)",
            "- **Active wallpapers**: (none)",
            "- **Locale**: zh_CN",
            "- **Bundle**: `com.loomscreen.pro`",
            "",
            "- **Recent activity**: (none recorded)",
            "",
            "</details>",
            "",
            "",
            "### What happened?",
            "<!-- describe the bug here -->",
            "",
            "### Steps to reproduce",
            "1.&nbsp;",
            "2.&nbsp;",
            "3.&nbsp;",
            "",
            "### Expected vs actual",
            "<!-- what did you expect? what happened instead? -->",
        ].joined(separator: "\n"))
        #expect(render(.simplifiedChinese) == [
            "<details><summary>诊断信息 — 自动生成，提交前请自行过目</summary>",
            "",
            "- **App**：\(app) 0.6.0（Build 1）— Pro 版",
            "- **macOS**：15.2（24C101）",
            "- **硬件**：Mac17,8 · Apple M4 Pro · 24 GB",
            "- **显示器**：（没有检测到）",
            "- **正在播放的壁纸**：（无）",
            "- **语言区域**：zh_CN",
            "- **Bundle**：`com.loomscreen.pro`",
            "",
            "- **最近活动**：（没有记录）",
            "",
            "</details>",
            "",
            "",
            "### 发生了什么？",
            "<!-- 在这里描述问题 -->",
            "",
            "### 复现步骤",
            "1.&nbsp;",
            "2.&nbsp;",
            "3.&nbsp;",
            "",
            "### 期望结果 vs 实际结果",
            "<!-- 你本来期待看到什么？实际看到的又是什么？ -->",
        ].joined(separator: "\n"))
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
