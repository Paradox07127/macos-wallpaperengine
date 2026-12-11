import Foundation
import IOKit.ps
import QuartzCore
import os.log

/// Implements the Agent-facing protocol. One instance per connection; all
/// lifecycle work hops onto a process-wide serial queue so an invalidate
/// can never interleave with the two halves of an acquire (contract §3).
/// `@unchecked Sendable`: every stored property except `agentProxyProvider`
/// is a `let`, assigned once in `accept(connection:)` before the connection
/// resumes, so no incoming call can observe it mid-write.
final class WallpaperXPCHandler: NSObject, WallpaperExtensionNumberDownloadXPCProtocol, @unchecked Sendable {
    private let store: SharedLibraryStore
    private let registry: SurfaceRegistry
    private let settings: SettingsProvider
    /// Must name the protocol the connection exported; the reply block is reinterpreted by it.
    private let choiceDownloadedReply: ChoiceDownloadedReply
    /// Derives the agent proxy per call rather than storing one:
    /// `connection.remoteObjectProxy` returns an autoreleased object nothing
    /// else owns, so a stored `weak` reference reads back nil (measured
    /// 2026-08-20) and every call silently did nothing; storing it strongly
    /// isn't an option either, since the connection already owns this
    /// handler via `exportedObject`, closing a cycle. Not `@Sendable`: it
    /// captures `NSXPCConnection` (Apple doesn't mark it Sendable) — safe
    /// since it's documented thread-safe (NSXPCConnection.h) and its
    /// callers run on `Self.queue`.
    /// `nonisolated(unsafe)`: set once in `accept(connection:)` before `resume()`, then only read on `Self.queue`.
    nonisolated(unsafe) var agentProxyProvider: (() -> WallpaperExtensionProxyXPCProtocol?)?

    static let queue = DispatchQueue(label: "com.loomscreen.wallpaper.lifecycle")
    private nonisolated(unsafe) static var systemLocked = false // read and written only on `queue` (com.loomscreen.wallpaper.lifecycle)
    private nonisolated(unsafe) static var systemAsleep = false // read and written only on `queue` (com.loomscreen.wallpaper.lifecycle)

    static func updateSystemState(registry: SurfaceRegistry, store: SharedLibraryStore,
                                  locked: Bool? = nil, asleep: Bool? = nil) {
        queue.async {
            if let locked {
                systemLocked = locked
            }
            if let asleep {
                systemAsleep = asleep
            }
            reapplyPolicy(registry: registry, store: store)
        }
    }

    /// Long enough to ride out a sleep/wake blink, short enough to stop
    /// burning power on a surface the system really did drop.
    private static let teardownGrace: TimeInterval = 15
    /// Ceiling on the deferred switch reply — past this the blink is the lesser
    /// evil compared with a wallpaper panel that never finishes switching.
    private static let firstFrameReplyTimeout: TimeInterval = 1.0

    init(store: SharedLibraryStore, registry: SurfaceRegistry, settings: SettingsProvider,
         choiceDownloadedReply: ChoiceDownloadedReply) {
        self.store = store
        self.registry = registry
        self.settings = settings
        self.choiceDownloadedReply = choiceDownloadedReply
        super.init()
    }

    // MARK: - Settings

    func provideSettingsViewModels(contentTypes: Any?, reply: @escaping @Sendable (Any?, Error?) -> Void) {
        Self.queue.async { [self] in
            let models = settings.makeViewModels()
            // An empty-but-valid reply beats an error: the panel then shows an
            // empty group instead of logging a 4099 and dropping us. A *nil*
            // object is not that reply — it is us failing to build anything.
            guard let object = SettingsViewModelsEncoder.makeXPCObject(models)
                ?? SettingsViewModelsEncoder.makeXPCObject(
                    SettingsViewModels(desktop: nil, screenSaver: nil)) else {
                reportUnbuildable("settings view models")
                reply(nil, NSError(domain: "com.loomscreen.wallpaper", code: 4))
                return
            }
            wpxLog.info("provideSettingsViewModels — \(models.desktop?.groups.first?.items.count ?? 0) item(s)")
            writeActiveHeartbeat()
            reply(object, nil)
        }
    }

    // MARK: - Lifecycle

    func acquire(id: Any?, request: Any?, reply: @escaping @Sendable (Any?, Error?) -> Void) {
        // Opaque XPC values: handed to the lifecycle queue and read only
        // there, so the one-way handoff is what makes this safe.
        nonisolated(unsafe) let id = id
        nonisolated(unsafe) let request = request
        Self.queue.async { [self] in
            let uuid = Self.surfaceUUID(id: id, request: request) ?? Self.fallbackUUID(forDisplayID: 0)
            let size = Self.sanitized(size: MirrorProbe.cgSize(named: "size", in: request))
            let scale = Self.sanitized(scale: MirrorProbe.cgFloat(named: "scaleFactor", in: request))
            let displayID = MirrorProbe.uint32(named: "directDisplayID", in: request)
            let isPreview = (MirrorProbe.value(named: "isPreview", in: request) as? Bool) ?? false
            let choiceID = Self.choiceID(from: request)

            guard let surface = registry.makeSurface(for: uuid) else {
                wpxLog.error("surface cap hit — refusing \(uuid.uuidString, privacy: .public)")
                reply(nil, NSError(domain: "com.loomscreen.wallpaper", code: 2))
                return
            }
            surface.teardownWorkItem?.cancel()
            surface.teardownWorkItem = nil
            surface.isPreview = isPreview
            surface.displayID = displayID

            // Re-acquire of a live surface: keep the same contextId, only
            // re-frame or swap the asset (contract §3.1, §9 坑 9).
            if surface.contextId != 0 {
                surface.bridge.reframe(size: size, scale: scale)
                // Rotation and resolution changes re-acquire the same surface.
                // Reframing only the root layer leaves the video sublayer at
                // the previous display's size, which crops or letterboxes the
                // picture until something forces a full acquire.
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                surface.renderer.layer.frame = CGRect(origin: .zero, size: size)
                surface.renderer.layer.contentsScale = scale
                CATransaction.commit()
                guard let context = PrivateClassFactory.remoteContext(contextId: surface.contextId) else {
                    reportUnbuildable("remote context")
                    reply(nil, NSError(domain: "com.loomscreen.wallpaper", code: 4))
                    return
                }

                guard let choiceID, choiceID != surface.choiceID || surface.playbackFailure != nil else {
                    writeActiveHeartbeat()
                    reply(context, nil)
                    return
                }
                surface.choiceID = choiceID
                // The choice is gone from the library: stop, but keep the
                // hosted context. The last frame is a better answer than the
                // black one a fresh empty context would give.
                if !canServeChoice(choiceID, displayID: displayID) {
                    surface.renderer.stop()
                    surface.resolvedItemID = nil
                    writeActiveHeartbeat()
                    reply(context, nil)
                    return
                }
                writeActiveHeartbeat()
                // Switching between two of our own wallpapers: the Agent
                // keeps compositing the OLD context until we reply, so the
                // held reply until the new video's first frame replaces the
                // blink with a clean hand-off (contract §3.1) — preview
                // surfaces reply at once so the picker stays responsive.
                if isPreview {
                    startPlayback(surface: surface, choiceID: choiceID, size: size, replyOnFirstFrame: nil)
                    reply(context, nil)
                    return
                }
                let once = ReplyOnce { error in reply(error == nil ? context : nil, error) }
                startPlayback(surface: surface, choiceID: choiceID, size: size) { error in once.fire(error) }
                // Past the ceiling the already-built context is the answer: the decoder may
                // still be opening the file, and an error would tell the Agent the switch failed.
                Self.queue.asyncAfter(deadline: .now() + Self.firstFrameReplyTimeout) {
                    once.fire(nil)
                }
                return
            }

            // Refuse before building anything. A context we cannot fill shows
            // as a black desktop, which is strictly worse than the Agent
            // keeping whatever it had (the panel can offer a stale tile long
            // after the app deleted the video behind it).
            if let choiceID, !canServeChoice(choiceID, displayID: displayID) {
                registry.remove(uuid)
                reply(nil, NSError(domain: "com.loomscreen.wallpaper", code: 3))
                return
            }

            guard let contextId = surface.bridge.makeContext(displayID: displayID, size: size, scale: scale) else {
                registry.remove(uuid)
                reply(nil, NSError(domain: "com.loomscreen.wallpaper", code: 1))
                return
            }
            // Before the layers and the decoder: a context we cannot hand over
            // is the same "refuse rather than build" case as the two above.
            guard let context = PrivateClassFactory.remoteContext(contextId: contextId) else {
                reportUnbuildable("remote context")
                surface.bridge.invalidate()
                registry.remove(uuid)
                reply(nil, NSError(domain: "com.loomscreen.wallpaper", code: 4))
                return
            }
            surface.contextId = contextId
            surface.choiceID = choiceID

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            surface.renderer.layer.frame = CGRect(origin: .zero, size: size)
            surface.renderer.layer.contentsScale = scale
            surface.bridge.rootLayer.addSublayer(surface.renderer.layer)
            CATransaction.commit()
            CATransaction.flush()

            // Seed a still so the context has composited content before we
            // reply — the Agent swaps to us on reply and would otherwise
            // show a blank surface (contract §3.1). Seeding the video's own
            // poster frame, not flat black, makes the switch read as the
            // wallpaper appearing rather than a black (or, on an untouched
            // surface, green) flash.
            surface.renderer.enqueueStill(posterURL: posterURL(for: choiceID, displayID: displayID), size: size)
            CATransaction.flush()

            if let choiceID {
                startPlayback(surface: surface, choiceID: choiceID, size: size, replyOnFirstFrame: nil)
            }
            writeActiveHeartbeat()
            wpxLog.info("acquire — surface \(uuid.uuidString, privacy: .public) ctx=\(contextId) preview=\(isPreview)")
            reply(context, nil)
        }
    }

    func update(id: Any?, request: Any?, reply: @escaping @Sendable (Error?) -> Void) {
        // Opaque XPC values: handed to the lifecycle queue and read only
        // there, so the one-way handoff is what makes this safe.
        nonisolated(unsafe) let id = id
        nonisolated(unsafe) let request = request
        Self.queue.async { [self] in
            let mode = MirrorProbe.enumCaseName(named: "presentationMode", in: request) ?? "default"
            let activity = MirrorProbe.enumCaseName(named: "activityState", in: request) ?? "active"
            let uuid = Self.surfaceUUID(id: id)

            let manifest = store.loadManifest()
            let targets: [WallpaperSurface] = if let uuid {
                registry.surface(for: uuid).map { [$0] } ?? []
            } else {
                registry.all
            }
            for surface in targets where !surface.isPreview {
                surface.lastPresentationMode = mode
                surface.lastActivityState = activity
                let rate = Self.rate(for: surface, playbackMode: manifest.playbackMode)
                if let choiceID = Self.admissionRetryChoice(surface, rate: rate) {
                    Self.startPlayback(surface: surface, choiceID: choiceID, size: surface.bridge.rootLayer.bounds.size,
                                       manifest: manifest, registry: registry, store: store, replyOnFirstFrame: nil)
                    continue
                }
                // Ease rather than cut, so the wallpaper settles into a still.
                surface.renderer.rampRate(to: rate, refreshLiveData: Self.isVisible(surface), hideClockCalendar: Self.hidesClockCalendar(surface, manifest: manifest))
            }
            wpxLog.info("update — mode=\(mode, privacy: .public) activity=\(activity, privacy: .public) targets=\(targets.count)")
            reply(nil)
        }
    }

    func invalidate(id: Any?, reply: @escaping @Sendable (Error?) -> Void) {
        // Opaque XPC values: handed to the lifecycle queue and read only
        // there, so the one-way handoff is what makes this safe.
        nonisolated(unsafe) let id = id
        Self.queue.async { [self] in
            // Acquires without a WallpaperID were keyed off the display; probe
            // the same field here or their surfaces can never be torn down and
            // the remote context leaks into the Agent's composite tree.
            let uuid = Self.surfaceUUID(id: id)
            guard let uuid, let surface = registry.surface(for: uuid) else {
                reply(nil)
                return
            }
            // Defer teardown: display wake and fast switching both
            // invalidate then immediately re-acquire the same surface
            // (contract §3.3). Strong captures on purpose: the connection
            // usually dies within the 15 s grace, and a no-op teardown
            // leaks the remote context until `killall WallpaperAgent`.
            // Registry and store outlive every connection (they belong to
            // the bridge), so nothing cycles.
            let registry = registry
            let store = store
            let work = DispatchWorkItem {
                // Sync, and before the context goes: the pump must not enqueue
                // into a dead context, and the layer teardown must not race it.
                surface.renderer.stopSync()
                surface.bridge.invalidate()
                registry.remove(uuid)
                // The work item's closure holds `surface` and the surface holds
                // the work item — break the cycle or every torn-down surface
                // (layer, decoder, context wrapper) lives until process exit.
                surface.teardownWorkItem = nil
                // Republish the heartbeat so the app stops claiming this
                // wallpaper is live the moment the surface really goes away.
                Self.writeActiveHeartbeat(registry: registry, store: store)
                wpxLog.info("invalidate — torn down \(uuid.uuidString, privacy: .public)")
            }
            surface.teardownWorkItem?.cancel()
            surface.teardownWorkItem = work
            Self.queue.asyncAfter(deadline: .now() + Self.teardownGrace, execute: work)
            reply(nil)
        }
    }

    func snapshot(id: Any?, reply: @escaping @Sendable (Any?, Error?) -> Void) {
        // Opaque XPC value: handed to the lifecycle queue and read only there.
        nonisolated(unsafe) let id = id
        Self.queue.async { [self] in
            let uuid = MirrorProbe.firstUUID(in: id)
            // Only fall back to "whatever is playing" when the request named no
            // surface. With two displays, answering for the wrong one puts
            // display B's poster on display A.
            let choiceID: String?
            if let uuid {
                choiceID = registry.surface(for: uuid)?.choiceID
            } else {
                choiceID = activeChoiceID()
            }
            let displayed: WallpaperSurface? = if let uuid {
                registry.surface(for: uuid)
            } else {
                registry.all.first { $0.choiceID == choiceID && !$0.isPreview }
            }
            let snapshot = displayed?.renderer.snapshot()
                ?? posterURL(for: choiceID, displayID: displayed?.displayID).flatMap { SnapshotFactory.makeIOSurface(imageURL: $0) }
            guard let surface = snapshot,
                  let object = PrivateClassFactory.snapshot(surface: surface) else {
                // No poster is not an error: the panel falls back to its own
                // placeholder, exactly as it did before this was implemented.
                reply(nil, nil)
                return
            }
            reply(object, nil)
        }
    }

    // MARK: - Choices

    func restoreSelectedChoices(for _: Any?, reply: @escaping @Sendable (Error?) -> Void) {
        // Published choices are already local; acquire owns restoring their surfaces.
        reply(nil)
    }

    func selectedChoicesDidChange(for id: Any?, reply: @escaping @Sendable (Error?) -> Void) {
        // Deliberately no renderer work: the callback carries no display,
        // and the system follows with invalidate + acquire (contract §9 坑
        // 7). The whole active set goes out, not just the notified choice:
        // with two displays on two videos, a single-value form marks the
        // other idle until the next acquire and the app deletes it. The
        // heartbeat reads each `registry.all` surface's `choiceID`, both
        // lifecycle-queue-confined — reading them from the XPC thread raced
        // `acquire`'s insert on a second display. Probing `id` stays here
        // so the opaque value never crosses.
        let choiceID = MirrorProbe.identifierFromDescription(id)
        Self.queue.async { [self] in
            Self.writeActiveHeartbeat(registry: registry, store: store, including: choiceID)
            reply(nil)
        }
    }

    /// Kept working even though our choices now report `.none` disposability
    /// (SettingsProvider): if a future macOS does route a removal here, it has
    /// to delete rather than reply success and strand the files on disk.
    func removeChoiceRequest(request: Any?, reply: @escaping @Sendable (Error?) -> Void) {
        // Opaque XPC value: handed to the lifecycle queue and read only there.
        nonisolated(unsafe) let request = request
        Self.queue.async { [self] in
            guard let choiceID = MirrorProbe.identifierFromDescription(request) else {
                // Nothing was removed, so "success" would leave the panel and
                // the disk disagreeing with no error anywhere.
                wpxLog.error("removeChoiceRequest without an identifier")
                reply(NSError(domain: "com.loomscreen.wallpaper", code: 6))
                return
            }
            let removed: SystemWallpaperManifest?
            do {
                removed = try SystemWallpaperLock.withExclusiveLock(root: store.sharedRoot()) {
                    // Inside the lock, and readable-or-nothing: `loadManifest()`
                    // reports a damaged index as an empty library, so the id was
                    // "not present" and we replied success while the files sat
                    // on disk. The app's `remove(itemID:)` throws here.
                    guard let manifest = store.loadManifestIfReadable() else {
                        throw NSError(domain: "com.loomscreen.wallpaper", code: 5)
                    }
                    return try SystemWallpaperLibrary.remove(
                        id: choiceID,
                        from: manifest,
                        videosDirectory: store.videosDirectory(),
                        persist: { try store.writeManifest($0) },
                        onFileRemovalFailure: { name, error in
                            wpxLog.error("could not delete \(name, privacy: .private): \(WPXLogPrivacy.summary(error), privacy: .public)")
                        }
                    )
                }
            } catch {
                // Unreadable index or a failed manifest write: nothing was
                // deleted, so the library is still consistent — report it
                // rather than claim success.
                wpxLog.error("removeChoiceRequest failed: \(WPXLogPrivacy.summary(error), privacy: .public)")
                reply(error)
                return
            }
            guard let updated = removed else {
                reply(nil)
                return
            }
            // Stop only the surfaces bound to this choice: other displays may be
            // playing something else and must keep running (upstream parity).
            let stopped = registry.all.filter { $0.choiceID == choiceID }
            for surface in stopped {
                surface.renderer.stop()
                surface.choiceID = nil
            }
            // Reclaim whatever the delete could not unlink; the app-side path
            // already sweeps and the two must not disagree about leftovers.
            SystemWallpaperLibrary.sweepOrphans(
                manifest: updated, videosDirectory: store.videosDirectory()
            )
            // The app polls this to decide whether a wallpaper is in use.
            writeActiveHeartbeat()
            wpxLog.info("removed choice \(choiceID, privacy: .public) — \(updated.items.count) left, stopped \(stopped.count) renderer(s)")
            // Without this the panel keeps showing the tile it just removed.
            invalidateAgentSnapshots()
            reply(nil)
        }
    }

    /// The push half of `provideSettingsViewModels`: same models, same
    /// encoder, our side calling the Agent over `remoteObjectInterface`.
    /// `invalidateSnapshots` alone only re-renders tiles the panel already
    /// holds, so a just-published or -deleted item didn't appear/disappear
    /// until the panel was closed and reopened.
    private func pushSettingsViewModels() {
        guard let proxy = agentProxyProvider?() else { return }
        guard let object = SettingsViewModelsEncoder.makeXPCObject(settings.makeViewModels()) else {
            reportUnbuildable("settings view models")
            return
        }
        proxy.updateSettingsViewModels(object) { error in
            if let error {
                wpxLog.error("updateSettingsViewModels failed: \(WPXLogPrivacy.summary(error), privacy: .public)")
            }
        }
    }

    private func invalidateAgentSnapshots() {
        guard let proxy = agentProxyProvider?() else {
            wpxLog.error("invalidateSnapshots skipped — no agent proxy")
            return
        }
        proxy.invalidateSnapshots { error in
            if let error {
                wpxLog.error("invalidateSnapshots failed: \(WPXLogPrivacy.summary(error), privacy: .public)")
            }
        }
    }

    func addChoiceRequest(request: Any?, onBehalfOfProcess: Any?, reply: @escaping @Sendable (Any?, Error?) -> Void) {
        reply(nil, nil)
    }

    func invokeContextMenuAction(menuItemID: Any?, groupItemID: Any?, reply: @escaping @Sendable (Error?) -> Void) {
        reply(nil)
    }

    // MARK: - Stubs (contract §11)

    @objc(isChoiceDownloadedWith:reply:)
    func isChoiceDownloaded(with _: Any?, reply: @escaping @convention(block) @Sendable (NSNumber?, Error?) -> Void) {
        switch choiceDownloadedReply {
        case .number:
            reply(NSNumber(value: true), nil)
        case .bool:
            unsafeBitCast(reply, to: (@convention(block) @Sendable (Bool, Error?) -> Void).self)(true, nil)
        }
    }

    func download(choiceID: Any?, reply: @escaping @Sendable (Error?) -> Void) -> Any? { reply(nil); return nil }
    func pauseDownload(for choiceID: Any?, reply: @escaping @Sendable (Error?) -> Void) { reply(nil) }
    func cancelDownload(for choiceID: Any?, reply: @escaping @Sendable (Error?) -> Void) { reply(nil) }
    func resumeDownload(for choiceID: Any?, reply: @escaping @Sendable (Error?) -> Void) { reply(nil) }
    func removeDownload(for choiceID: Any?, reply: @escaping @Sendable (Error?) -> Void) { reply(nil) }
    func migrateSelectedChoice(for id: Any?, reply: @escaping @Sendable (Any?, Error?) -> Void) { reply(nil, nil) }
    func migrate(from: Any?, to: Any?, reply: @escaping @Sendable (Error?) -> Void) { reply(nil) }
    func skipShuffledContent(id: Any?, reply: @escaping @Sendable (Error?) -> Void) { reply(nil) }
    func canSkipShuffledContent(id: Any?, reply: @escaping @Sendable (Bool, Error?) -> Void) { reply(false, nil) }
    func handleDebugRequest(for request: Any?, reply: @escaping @Sendable (Any?, Error?) -> Void) { reply(nil, nil) }
    func handleNotification(named: Any?, reply: @escaping @Sendable (Error?) -> Void) { reply(nil) }

    // MARK: - Helpers

    /// `verifyRuntimeLayout` only proves the private classes still exist —
    /// one that keeps its name but changes the raw-written layout fails
    /// here instead, per call. The old shape was `reply(nil, nil)` next to
    /// a `runtimeHealthy: true` beat, so the panel went blank while the app
    /// reported fine; the health bit must mean "this call really produced
    /// the object", and every later success rewrites it true.
    private func reportUnbuildable(_ what: String) {
        wpxLog.error("could not build \(what, privacy: .public) — the private layout changed under us")
        // Disarm the keep-alive with it: a timer republishing "healthy" every
        // two minutes would paper over the failure just recorded. The next
        // call that does produce an object re-arms it.
        Self.heartbeatKeepAlive?.cancel()
        Self.heartbeatKeepAlive = nil
        store.writeHeartbeat(activeChoiceID: nil, runtimeHealthy: false)
    }

    /// The one ladder acquire, update and invalidate all key off — they
    /// used to disagree, filing a surface under the *request*'s
    /// `directDisplayID` (acquire) vs. the *id*'s (the other two), so a
    /// WallpaperID-less acquire got updates for every display and an
    /// invalidate that could never find it. Nil only with no identity at
    /// all: acquire has a terminal fallback, the other two treat it as "not
    /// this surface".
    private static func surfaceUUID(id: Any?, request: Any? = nil) -> UUID? {
        if let uuid = MirrorProbe.firstUUID(in: id) { return uuid }
        if let displayID = MirrorProbe.uint32(named: "directDisplayID", in: id) {
            return fallbackUUID(forDisplayID: displayID)
        }
        return MirrorProbe.uint32(named: "directDisplayID", in: request)
            .map { fallbackUUID(forDisplayID: $0) }
    }

    /// The file this choice would play, or nil when the library cannot serve
    /// it — damaged manifest, entry gone, or asset deleted. Acquire consults
    /// this *before* building a context: handing the Agent a context we cannot
    /// fill is what turns a stale panel tile into a black desktop.
    private func canServeChoice(_ choiceID: String, displayID: UInt32?) -> Bool {
        guard let manifest = store.loadManifestIfReadable() else { return false }
        return choiceID == SystemWallpaperManifest.selectedChoiceID
            || Self.playable(choiceID, displayID: displayID, in: manifest, store: store) != nil
    }

    /// `manifest` nil = unreadable.
    private static func playable(_ choiceID: String, displayID: UInt32?, in manifest: SystemWallpaperManifest?,
                                 store: SharedLibraryStore) -> (item: SystemWallpaperManifest.Item, url: URL)? {
        guard let manifest else {
            wpxLog.error("manifest unreadable — refusing to serve \(choiceID, privacy: .public)")
            return nil
        }
        guard let item = manifest.item(for: choiceID, displayID: displayID) else {
            wpxLog.error("choice \(choiceID, privacy: .public) not in manifest")
            return nil
        }
        let url = store.videoURL(for: item)
        guard FileManager.default.fileExists(atPath: url.path) else {
            wpxLog.error("video missing: \(url.lastPathComponent, privacy: .private)")
            return nil
        }
        return (item, url)
    }

    private func startPlayback(surface: WallpaperSurface, choiceID: String, size: CGSize,
                               replyOnFirstFrame: (@Sendable (Error?) -> Void)?) {
        Self.startPlayback(surface: surface, choiceID: choiceID, size: size, manifest: store.loadManifestIfReadable(),
                           registry: registry, store: store, replyOnFirstFrame: replyOnFirstFrame)
    }

    /// Item, file and playback mode all come from `manifest`, so the recorded item is the one that plays.
    private static func startPlayback(surface: WallpaperSurface, choiceID: String, size: CGSize,
                                      manifest: SystemWallpaperManifest?, registry: SurfaceRegistry, store: SharedLibraryStore,
                                      replyOnFirstFrame: (@Sendable (Error?) -> Void)?) {
        guard let (item, url) = playable(choiceID, displayID: surface.displayID, in: manifest, store: store) else {
            if choiceID == SystemWallpaperManifest.selectedChoiceID,
               manifest?.items.isEmpty == true || manifest?.isCleared(displayID: surface.displayID) == true {
                // An empty library keeps the placeholder poster seeded by acquire; only a cleared display goes black.
                if manifest?.isCleared(displayID: surface.displayID) == true {
                    surface.renderer.stop()
                    surface.resolvedItemID = nil
                    surface.renderer.enqueueStill(posterURL: nil, size: size)
                }
                replyOnFirstFrame?(nil)
                return
            }
            replyOnFirstFrame?(NSError(domain: "com.loomscreen.wallpaper", code: 3))
            return
        }
        surface.playbackGeneration &+= 1
        surface.publishedAt = item.addedAt
        surface.publishedContentIdentity = WallpaperPublishedContentIdentity.read(at: url)
        surface.resolvedItemID = item.id
        surface.playbackFailure = nil
        // Picker previews use their prepared poster; loading a full scene for every tile exhausts the provider budget.
        if surface.isPreview, url.pathExtension == "scene" {
            // A previous video's pump would otherwise keep replacing the poster.
            surface.renderer.stop()
            surface.renderer.enqueueStill(posterURL: posterURL(for: item, store: store), size: size)
            replyOnFirstFrame?(nil)
            return
        }
        let generation = surface.playbackGeneration
        let uuid = surface.uuid
        let initialRate = surface.isPreview ? 1 : rate(for: surface, playbackMode: manifest?.playbackMode ?? .always)
        surface.renderer.start(url: url, initialRate: initialRate, refreshLiveData: isVisible(surface), hideClockCalendar: hidesClockCalendar(surface, manifest: manifest), onFirstFrame: {
            replyOnFirstFrame?(nil)
        }, onFailure: { [weak registry] code in
            Self.queue.async { [weak registry] in
                guard let registry, let current = registry.surface(for: uuid),
                      current.playbackGeneration == generation else { return }
                current.playbackFailure = code
                current.renderer.stop()
                Self.writeActiveHeartbeat(registry: registry, store: store)
                current.renderer.enqueueStill(posterURL: posterURL(for: item, store: store), size: size)
                replyOnFirstFrame?(NSError(domain: "com.loomscreen.wallpaper", code: 8))
            }
        }, onHealthChange: { [weak registry] in
            Self.queue.async { [weak registry] in
                guard let registry else { return }
                Self.writeActiveHeartbeat(registry: registry, store: store)
            }
        })
    }

    /// The policy has had an `onBattery` input since day one but nothing ever
    /// set it, so both of its branches were dead. IOPowerSources is the only
    /// battery API a sandboxed appex can read.
    private static func isOnBattery() -> Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return false
        }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?
                .takeUnretainedValue() as? [String: Any],
                let state = description[kIOPSPowerSourceStateKey] as? String else { continue }
            if state == kIOPSBatteryPowerValue { return true }
        }
        return false
    }

    /// XPC replies must run exactly once; the first-frame callback and the
    /// timeout race by design.
    /// `pending` is swapped out under `lock`; the body runs outside it.
    private final class ReplyOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: ((Error?) -> Void)?

        init(_ body: @escaping (Error?) -> Void) {
            pending = body
        }

        func fire(_ error: Error?) {
            lock.lock()
            let body = pending
            pending = nil
            lock.unlock()
            body?(error)
        }
    }

    /// The JPEG the app writes next to each published video.
    private func posterURL(for choiceID: String?, displayID: UInt32? = nil) -> URL? {
        let manifest = store.loadManifest()
        guard let choiceID, let item = manifest.item(for: choiceID, displayID: displayID) else {
            return choiceID == SystemWallpaperManifest.selectedChoiceID && !manifest.isCleared(displayID: displayID)
                ? Bundle.main.url(forResource: "SelectedWallpaper", withExtension: "png") : nil
        }
        return Self.posterURL(for: item, store: store)
    }

    private static func posterURL(for item: SystemWallpaperManifest.Item, store: SharedLibraryStore) -> URL? {
        guard let thumbnailFileName = item.thumbnailFileName else { return nil }
        let url = store.videosDirectory().appendingPathComponent(thumbnailFileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func activeChoiceID() -> String? {
        registry.all.first(where: { !$0.isPreview })?.choiceID
    }

    /// Every choice a non-preview surface is showing — with two displays on
    /// two videos, both count as "on screen" (the single-value field would
    /// mark the second one removable-and-idle in the app). Static so the
    /// deferred teardown can publish it after its handler is gone.
    static func writeActiveHeartbeat(
        registry: SurfaceRegistry,
        store: SharedLibraryStore,
        including extraChoiceID: String? = nil
    ) {
        var seen = Set<String>()
        var active: [String] = []
        // A just-selected choice may have no surface yet; counting it in errs
        // toward "in use", which is the safe side of a delete decision.
        if let extraChoiceID, seen.insert(extraChoiceID).inserted { active.append(extraChoiceID) }
        for surface in registry.all where !surface.isPreview {
            guard let id = surface.choiceID, seen.insert(id).inserted else { continue }
            active.append(id)
        }
        let manifest = store.loadManifest()
        var failures: [String: String] = [:]
        for surface in registry.all where !surface.isPreview && surface.choiceID != nil {
            // The renderer keeps the last item it started when a newer selection cannot play.
            let itemID = surface.resolvedItemID ?? manifest.item(for: surface.choiceID, displayID: surface.displayID)?.id
            if let itemID, seen.insert(itemID).inserted {
                active.append(itemID)
            }
            if let id = itemID ?? surface.choiceID, let failure = surface.playbackFailure, failure != retryableFailure {
                failures[id] = failure
            }
        }
        let serving = registry.all.filter { !$0.isPreview && $0.choiceID != nil }
        let displayIDs: [UInt32]? = serving.isEmpty || serving.contains { $0.displayID == nil }
            ? nil : Array(Set(serving.compactMap(\.displayID)))
        let tile = serving.filter { $0.choiceID == SystemWallpaperManifest.selectedChoiceID }
        let tileDisplayIDs: [UInt32]? = tile.contains { $0.displayID == nil } ? nil : Array(Set(tile.compactMap(\.displayID)))
        store.writeHeartbeat(activeChoiceID: active.first, activeChoiceIDs: active, activeDisplayIDs: displayIDs,
                             selectedTileDisplayIDs: tileDisplayIDs,
                             runtimeHealthy: true, playbackFailures: failures,
                             leakedRenderThreadCount: WallpaperSceneAdmission.shared.leakedRenderThreadCount)
        syncHeartbeatKeepAlive(registry: registry, store: store)
    }

    /// The app reads a beat older than `heartbeatFreshnessInterval` (300 s,
    /// WallpaperExportService) as "the extension is not running". A wallpaper
    /// that is simply playing sends us nothing — no acquire, no settings
    /// request, and `update` only on a state change — so after five minutes the
    /// app showed "Ready — pick one" under a visibly running wallpaper.
    private static let heartbeatKeepAliveInterval = 120

    /// Lifecycle queue only, like everything else the registry touches.
    nonisolated(unsafe) private static var heartbeatKeepAlive: DispatchSourceTimer?

    /// Armed while a non-preview surface is live, disarmed with the last one.
    /// Hangs off `writeActiveHeartbeat` because every path that changes the
    /// active set already goes through it. A coalescable timer, not a render
    /// tick: it encodes a few hundred bytes and writes one file.
    private static func syncHeartbeatKeepAlive(registry: SurfaceRegistry, store: SharedLibraryStore) {
        guard registry.all.contains(where: { !$0.isPreview }) else {
            heartbeatKeepAlive?.cancel()
            heartbeatKeepAlive = nil
            return
        }
        guard heartbeatKeepAlive == nil else { return }
        // The registry is confined to this queue, and the timer fires on it.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + .seconds(heartbeatKeepAliveInterval),
            repeating: .seconds(heartbeatKeepAliveInterval),
            leeway: .seconds(30)
        )
        timer.setEventHandler {
            writeActiveHeartbeat(registry: registry, store: store)
        }
        heartbeatKeepAlive = timer
        timer.resume()
    }

    private func writeActiveHeartbeat() {
        Self.writeActiveHeartbeat(registry: registry, store: store)
    }

    /// From the bridge's invalidation handler: the Agent just dropped its proxy, and RunningBoard suspends this process about 100 ms later — the one moment a superseded idle instance can retire without leaving the Agent a dead proxy (it never reconnects on interruption, it errors 4099 until its own 5-minute disconnection).
    static func evaluateIdleRetirement(
        registry: SurfaceRegistry,
        store: SharedLibraryStore,
        hasLiveConnections: @escaping @Sendable () -> Bool
    ) {
        // The registry is confined to this queue.
        queue.async {
            ProviderStaleness.exitIfIdleAndSuperseded(
                registry: registry, store: store, hasLiveConnections: hasLiveConnections
            )
        }
    }

    /// The tier for one surface, from its last known system state plus the
    /// manifest as it stands right now. Shared by `update` and the Darwin
    /// notification path so the two can never disagree.
    static func rate(for surface: WallpaperSurface, playbackMode: SystemWallpaperPlaybackMode) -> Double {
        let input = PlaybackPolicyInput(
            thermalState: ProcessInfo.processInfo.thermalState,
            onBattery: isOnBattery(),
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            systemRequestedPause: systemAsleep || surface.lastActivityState.contains("suspended")
                || surface.lastPresentationMode == "idle",
            isLockScreen: systemLocked || surface.lastPresentationMode == "locked",
            playbackMode: playbackMode
        )
        return PlaybackPolicy.rate(for: PlaybackPolicy.tier(for: input))
    }

    private static func hidesClockCalendar(_ surface: WallpaperSurface, manifest: SystemWallpaperManifest?) -> Bool {
        (manifest?.hideClockCalendarOnLockScreen ?? true)
            && (systemLocked || surface.lastPresentationMode == "locked")
    }

    /// Admission timing out is the one failure that clears once another scene frees its slot; every other code is terminal.
    private static let retryableFailure = "scene.busy"

    /// The choice to restart on a policy pass, or nil when the surface should only re-ramp.
    private static func admissionRetryChoice(_ surface: WallpaperSurface, rate: Double) -> String? {
        guard surface.playbackFailure == retryableFailure, !surface.isPreview, rate > 0, isVisible(surface) else { return nil }
        return surface.choiceID
    }

    private static func isVisible(_ surface: WallpaperSurface) -> Bool {
        !systemAsleep && !surface.lastActivityState.contains("suspended") && surface.lastPresentationMode != "idle"
            && ProcessInfo.processInfo.thermalState != .critical
    }

    /// Entered from the Darwin `libraryChanged` notification: the user just
    /// flipped the playback-mode switch (or edited the library) in the app,
    /// and a running wallpaper should follow now, not at the next system
    /// update callback.
    static func reapplyPolicy(registry: SurfaceRegistry, store: SharedLibraryStore) {
        // The registry is confined to the lifecycle queue; the Darwin callback only hops it there.
        queue.async {
            guard let manifest = store.loadManifestIfReadable() else {
                // Damaged index: touch nothing. Treating it as an empty library
                // would stop every running wallpaper.
                wpxLog.error("library changed — manifest unreadable, left surfaces alone")
                return
            }
            var dropped = 0
            for surface in registry.all {
                if let choiceID = surface.choiceID, choiceID != SystemWallpaperManifest.selectedChoiceID,
                   manifest.item(for: choiceID, displayID: surface.displayID) == nil {
                    // The user deleted this one in the app. Stop now: the app's
                    // delete path never reaches the Agent, so without this the
                    // desktop keeps playing a video the library no longer has.
                    surface.renderer.stop()
                    surface.choiceID = nil
                    dropped += 1
                    continue
                }
                guard !surface.isPreview else { continue }
                let rate = rate(for: surface, playbackMode: manifest.playbackMode)
                if let choiceID = admissionRetryChoice(surface, rate: rate) {
                    startPlayback(surface: surface, choiceID: choiceID, size: surface.bridge.rootLayer.bounds.size,
                                  manifest: manifest, registry: registry, store: store, replyOnFirstFrame: nil)
                    continue
                }
                surface.renderer.rampRate(to: rate, refreshLiveData: isVisible(surface), hideClockCalendar: hidesClockCalendar(surface, manifest: manifest))
            }
            if dropped > 0 { writeActiveHeartbeat(registry: registry, store: store) }
            wpxLog.info("policy re-applied — \(registry.all.count) surface(s), dropped \(dropped)")
        }
    }

    /// Restarts each changed publication, including an upgraded capsule that keeps its library ID and date.
    static func retargetSurfaces(registry: SurfaceRegistry, store: SharedLibraryStore) {
        queue.async {
            guard let manifest = store.loadManifestIfReadable() else { return }
            for surface in registry.all {
                guard let id = surface.choiceID else { continue }
                guard let item = manifest.item(for: id, displayID: surface.displayID) else {
                    surface.renderer.stop()
                    surface.resolvedItemID = nil
                    // stop() leaves the last frame on screen; a cleared display shows black.
                    if manifest.isCleared(displayID: surface.displayID) {
                        surface.renderer.enqueueStill(posterURL: nil, size: surface.bridge.rootLayer.bounds.size)
                    }
                    continue
                }
                let identity = WallpaperPublishedContentIdentity.read(at: store.videoURL(for: item))
                guard surface.publishedAt != item.addedAt || surface.resolvedItemID != item.id
                    || surface.publishedContentIdentity != identity else { continue }
                startPlayback(surface: surface, choiceID: id, size: surface.bridge.rootLayer.bounds.size, manifest: manifest,
                              registry: registry, store: store, replyOnFirstFrame: nil)
            }
            writeActiveHeartbeat(registry: registry, store: store)
        }
    }

    /// Called on every live connection after a library change so the wallpaper
    /// panel drops tiles for choices the app just deleted. `removeChoiceRequest`
    /// cannot cover this: the panel's own Remove is disabled for our provider,
    /// so the app is the only delete path users have.
    func libraryDidChange() {
        Self.queue.async { [self] in
            pushSettingsViewModels()
            invalidateAgentSnapshots()
        }
    }

    /// The panel and Agent normally send sane values; these guards are about
    /// arithmetic safety, not trust — `Int(CGFloat.nan)` traps, and a huge
    /// size becomes a huge IOSurface allocation.
    private static func sanitized(size: CGSize?) -> CGSize {
        let fallback = CGSize(width: 1920, height: 1080)
        guard let size, size.width.isFinite, size.height.isFinite,
              size.width >= 1, size.height >= 1,
              size.width <= 16384, size.height <= 16384 else { return fallback }
        return size
    }

    private static func sanitized(scale: CGFloat?) -> CGFloat {
        guard let scale, scale.isFinite, scale >= 1, scale <= 4 else { return 2 }
        return scale
    }

    /// Some acquires arrive without a WallpaperID; key them off the display so
    /// they still get a stable, reusable surface.
    static func fallbackUUID(forDisplayID displayID: UInt32) -> UUID {
        var bytes = [UInt8](repeating: 0, count: 16)
        withUnsafeBytes(of: displayID.littleEndian) { raw in
            for (index, byte) in raw.enumerated() { bytes[index] = byte }
        }
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private static func choiceID(from request: Any?) -> String? {
        if let data = MirrorProbe.data(named: "configuration", in: request),
           let text = String(data: data, encoding: .utf8), !text.isEmpty {
            return text
        }
        if let identifier = MirrorProbe.value(named: "identifier", in: request) as? String, !identifier.isEmpty {
            return identifier
        }
        return MirrorProbe.identifierFromDescription(request)
    }
}
