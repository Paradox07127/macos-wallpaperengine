#if !LITE_BUILD
import Foundation
import LiveWallpaperCore

extension SteamCMDDoctorService {

    // MARK: - Workshop content folder

    /// Whether the Workshop items Steam has already downloaded are reachable. Separate from `workingDirectory`, which only proves `config.vdf` is readable: a Steam profile with no Wallpaper Engine subscriptions has a perfectly good config and no content folder at all.
    /// That difference is exactly what a user staring at an empty library needs told.
    func runWorkshopContentProbe() {
        guard workdirBookmarkData != nil else {
            setProbe(.workshopContent, status: .yellow(
                message: String(
                    localized: "Authorize your Steam library folder to check this.",
                    bundle: .appLanguage, comment: "Workshop content diagnostic when the Steam library has not been authorized."
                ),
                command: nil
            ))
            return
        }
        do {
            let access = try beginWorkdirAccess()
            defer { access.end() }

            let content = SteamLibraryPaths.workshopContentRoot(steamRoot: access.url)
            let path = content.path(percentEncoded: false)
            var isDirectory = ObjCBool(false)
            guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
                setProbe(.workshopContent, status: .yellow(
                    message: String(
                        localized: "No Wallpaper Engine Workshop folder yet. It appears once the first item is downloaded.",
                        bundle: .appLanguage, comment: "Workshop content diagnostic when the content folder does not exist."
                    ),
                    command: nil
                ))
                return
            }
            guard let entries = try? fileManager.contentsOfDirectory(atPath: path) else {
                setProbe(.workshopContent, status: .red(
                    message: redacted(String(
                        localized: "The Workshop content folder can't be read.",
                        bundle: .appLanguage, comment: "Workshop content diagnostic when the folder exists but is unreadable."
                    )),
                    command: nil
                ))
                return
            }
            let items = entries.filter { SteamLibraryPaths.isSafeWorkshopID($0) }.count
            setProbe(.workshopContent, status: .green(detail: String(
                localized: "\(items) Workshop items readable.",
                bundle: .appLanguage, locale: AppLanguagePreference.current.locale,
                comment: "Workshop content diagnostic detail; %lld is how many downloaded items were found."
            )))
        } catch {
            setProbe(.workshopContent, status: .red(message: redacted(error.localizedDescription), command: nil))
        }
    }

    // MARK: - Scene resources

    /// Whether the Wallpaper Engine shared assets are actually reachable. A bookmark that no longer resolves is the failure worth catching: scenes still render, they just quietly drop every layer that referenced the shared assets, so nothing else in the app reports it.
    func runSceneResourcesProbe() {
        let library = WPEEngineAssetsLibrary.shared
        guard library.isAuthorized || WPEEngineAssetsLibrary.managedInstallRoot() != nil else {
            setProbe(.sceneResources, status: .yellow(
                message: String(
                    localized: "Not linked. Scenes render, but layers that need Wallpaper Engine's shared assets are skipped.",
                    bundle: .appLanguage, comment: "Scene resources diagnostic when no Wallpaper Engine install is linked."
                ),
                command: nil
            ))
            return
        }
        guard let root = library.resolveAuthorizedRoot() else {
            setProbe(.sceneResources, status: .red(
                message: String(
                    localized: "The linked Wallpaper Engine folder can no longer be opened. Link it again.",
                    bundle: .appLanguage, comment: "Scene resources diagnostic when the stored bookmark no longer resolves."
                ),
                command: nil
            ))
            return
        }
        let didStart = root.startAccessingSecurityScopedResource()
        defer { if didStart { root.stopAccessingSecurityScopedResource() } }
        guard fileManager.fileExists(atPath: root.path(percentEncoded: false)) else {
            setProbe(.sceneResources, status: .red(
                message: redacted(String(
                    localized: "The linked Wallpaper Engine folder is missing.",
                    bundle: .appLanguage, comment: "Scene resources diagnostic when the linked folder no longer exists."
                )),
                command: nil
            ))
            return
        }
        switch library.releaseHealth {
        case .unreadable:
            setProbe(.sceneResources, status: .red(
                message: String(
                    localized: "The Wallpaper Engine assets can't be read. Check the folder's permissions or link it again.",
                    bundle: .appLanguage, comment: "Scene resources diagnostic when the linked assets folder or one of its required files can't be read."
                ),
                command: nil
            ))
        case .incomplete:
            setProbe(.sceneResources, status: .yellow(
                message: String(
                    localized: "The Wallpaper Engine assets are missing files that version 2.9 needs. Download them again or verify Wallpaper Engine's files in Steam.",
                    bundle: .appLanguage, comment: "Scene resources diagnostic when the linked assets lack files required by Wallpaper Engine 2.9."
                ),
                command: nil
            ))
        case .obsolete:
            setProbe(.sceneResources, status: .yellow(
                message: String(
                    localized: "The linked Wallpaper Engine assets predate version 2.9. Update Wallpaper Engine so scenes render as intended.",
                    bundle: .appLanguage, comment: "Scene resources diagnostic when the linked assets are older than Wallpaper Engine 2.9."
                ),
                command: nil
            ))
        case .current:
            setProbe(.sceneResources, status: .green(detail: redacted(String(
                localized: "Shared assets are readable.",
                bundle: .appLanguage, comment: "Scene resources diagnostic detail when the assets folder is reachable."
            ))))
        }
    }

    // MARK: - Connector

    /// Whether the unsandboxed helper answers at all. `locateSteamCMDBinary` fails only when the connector gave no usable reply (a successful call that finds nothing still decodes a result), so it separates "the helper is not running" from "there is no SteamCMD".
    /// Every other failure in this list confuses those two.
    func runConnectorProbe() async {
        if case let .failure(failure) = await SteamConnectorClient.locateSteamCMDBinary() {
            if resetIfCancelled(.connector) {
                return
            }
            setProbe(.connector, status: .red(message: failure.userFacingReason, command: nil), connectorFailed: true)
            return
        }
        setProbe(.connector, status: .green(detail: String(
            localized: "The background helper responded.",
            bundle: .appLanguage, comment: "Connector diagnostic detail when the XPC service replies."
        )))
    }
}
#endif
