#if !LITE_BUILD
import AppKit
import Foundation
@testable import LiveWallpaper
import LiveWallpaperCore
import Observation
import os
import SwiftUI
import Testing
@preconcurrency import Translation

@Suite("WPE property label translation eligibility")
struct PropertyLabelTranslatorTests {
    private let english = Locale.Language(identifier: "en")
    private let simplifiedChinese = Locale.Language(identifier: "zh-Hans")
    private let japanese = Locale.Language(identifier: "ja")

    @Test("Kanji-only Japanese stays as authored while words shared with Chinese still translate")
    func kanjiOnlyJapaneseSkips() {
        #expect(!WPEPropertyLabelTranslator.needsTranslation("東京駅", target: english))
        #expect(!WPEPropertyLabelTranslator.needsTranslation("天気予報", target: english))
        #expect(WPEPropertyLabelTranslator.needsTranslation("静音", target: english))
        #expect(WPEPropertyLabelTranslator.needsTranslation("原神", target: english))
    }

    @MainActor
    @Test("A pair without an installed pack never configures a session and keeps the author label")
    @available(macOS 15.0, *)
    func uninstalledPairStaysOriginal() async {
        let label = "显示触发区域"
        let translator = WPEPropertyLabelTranslator(targetLanguage: english, isInstalled: { _, _ in false })
        translator.enqueue(labels: [label])
        await translator.availabilityCheck?.value
        #expect(translator.configuration == nil)
        #expect(translator.takePending().isEmpty)
        #expect(translator.displayText(for: label) == label)
        translator.enqueue(labels: [label])
        #expect(translator.availabilityCheck == nil, "re-checked a label already found to have no installed pack")
    }

    @MainActor
    @Test("A label already in the app language translates once the app switches to another language")
    @available(macOS 15.0, *)
    func retargetTranslatesLabelsSeenInTargetLanguage() async {
        let label = "显示触发区域"
        let translator = WPEPropertyLabelTranslator(targetLanguage: simplifiedChinese, isInstalled: { _, _ in true })
        translator.enqueue(labels: [label])
        #expect(translator.availabilityCheck == nil)

        translator.retarget(to: english)
        await translator.availabilityCheck?.value
        #expect(translator.configuration?.target == english, "a label seen in the old target language was never queued for the new one")
        #expect(translator.takePending() == [label])
    }

    @MainActor
    @Test("Chinese variants drain separately and cancelled labels can be retried")
    @available(macOS 15.0, *)
    func mixedLanguageQueuePreservesUnfinishedLabels() async {
        let translator = WPEPropertyLabelTranslator(targetLanguage: english, isInstalled: { _, _ in true })
        let chinese = "显示触发区域并启用音频响应"
        let traditional = "顯示觸發區域並啟用音頻響應"
        translator.enqueue(labels: [chinese, traditional])
        await translator.availabilityCheck?.value
        let first = translator.takePending()
        #expect(first == [chinese])
        translator.restorePending(first[...])
        #expect(translator.takePending() == first)
        translator.restorePending([])
        await translator.availabilityCheck?.value
        #expect(translator.takePending() == [traditional])
    }

    @MainActor
    @Test("A label queued while a session is draining joins its queue instead of restarting the session", .timeLimit(.minutes(1)))
    @available(macOS 15.0, *)
    func enqueueDuringTranslationKeepsSession() async {
        let translator = WPEPropertyLabelTranslator(targetLanguage: english, isInstalled: { _, _ in true })
        translator.enqueue(labels: ["显示触发区域"])
        await translator.availabilityCheck?.value
        let version = translator.configuration?.version
        #expect(version != nil)
        #expect(translator.takePending() == ["显示触发区域"])

        translator.enqueue(labels: ["音频响应"])
        #expect(translator.configuration?.version == version, "a new card restarted the running session")
        #expect(translator.availabilityCheck == nil)
        #expect(translator.takePending() == ["音频响应"])
    }

    @MainActor
    private func cachedTranslator(
        _ url: URL, target: Locale.Language? = nil
    ) -> WPEPropertyLabelTranslator {
        WPEPropertyLabelTranslator(
            targetLanguage: target ?? english, isInstalled: { _, _ in true },
            nameCache: WallpaperNameTranslationCache(fileURL: url)
        )
    }

    private func scratchCacheURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("PropertyLabelTranslatorTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("names.json", isDirectory: false)
    }

    @MainActor
    @Test("A different target language never reads another language's cached names")
    @available(macOS 15.0, *)
    func cacheIsPerTargetLanguage() {
        let url = scratchCacheURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let title = "夕阳下的海边小镇"
        let translator = cachedTranslator(url)
        translator.enqueue(labels: [title], persist: true)
        translator.store([(title, "Seaside town at sunset")])

        #expect(cachedTranslator(url, target: japanese).displayText(for: title) == title)
        translator.retarget(to: japanese)
        #expect(translator.displayText(for: title) == title, "the English cache answered for a Japanese target")
        translator.retarget(to: english)
        #expect(translator.displayText(for: title) == "Seaside town at sunset")
    }
}
#endif
