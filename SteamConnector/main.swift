import Foundation
import os

class ServiceDelegate: NSObject, NSXPCListenerDelegate {
    private static var callerRequirement: String? {
        let hostURL = Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        return XPCCallerRequirement.forHost(
            at: hostURL,
            identifier: Bundle(url: hostURL)?.bundleIdentifier,
            teamIdentifier: XPCCallerRequirement.ownTeamIdentifier(),
            log: Logger(subsystem: "com.loomscreen.pro.SteamConnector", category: "connection")
        )
    }

    func listener(_: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        guard let callerRequirement = Self.callerRequirement else { return false }
        newConnection.setCodeSigningRequirement(callerRequirement)
        newConnection.exportedInterface = NSXPCInterface(with: (any SteamConnectorProtocol).self)

        // Reverse channel for progress. Installing Wallpaper Engine runs for
        // minutes; without this the app would sit on one reply block with
        // nothing to show.
        newConnection.remoteObjectInterface = NSXPCInterface(with: (any SteamConnectorProgressProtocol).self)

        let exportedObject = SteamConnector()
        exportedObject.progressSink = newConnection.remoteObjectProxy as? any SteamConnectorProgressProtocol
        newConnection.exportedObject = exportedObject
        // The connection is the client's interest in its work: an app that
        // cancelled, quit, or crashed must not leave SteamCMD downloading for
        // nobody. Strong capture: the connection is the only other owner and XPC
        // releases it on invalidation, so a weak one can be nil before this runs.
        newConnection.invalidationHandler = { [exportedObject] in
            exportedObject.clientWentAway()
        }
        newConnection.resume()
        return true
    }
}

let delegate = ServiceDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
