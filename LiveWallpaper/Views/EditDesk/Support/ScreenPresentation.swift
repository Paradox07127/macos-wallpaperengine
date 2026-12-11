import AppKit
import Foundation
import IOKit
import LiveWallpaperCore

enum DisplayKind: Equatable {
    case macBookPro
    case macBookAir
    case builtinOther
    case studioDisplay
    case proDisplayXDR
    case external
}

/// Pure presentation helpers for the Edit Desk stage's display badge and name row
/// (design handoff SCREENS.md S1: "类型角标" / "名称行").
enum ScreenPresentation {
    /// Verbatim glyphs, not translated — same rule as `VideoFormatBadge.displayLabel`.
    /// `systemName`: macOS's own name for a renamed display, standing in for EXTERNAL; nil when it was not renamed.
    static func badgeText(
        kind: DisplayKind, systemName: String? = nil, diagonalInches: Double?, refreshRate: Int?, isHDR: Bool = false
    ) -> String {
        var segments = [prefix(for: kind)]
        if kind == .external, let systemName, !systemName.isEmpty {
            let name = systemName.uppercased()
            segments[0] = name.count > systemNameLimit ? String(name.prefix(systemNameLimit)) + "…" : name
        }
        if let diagonalInches {
            segments.append("\(Int(diagonalInches.rounded()))″")
        }
        if let refreshRate {
            segments.append("\(refreshRate) Hz")
        }
        if isHDR {
            segments.append("HDR")
        }
        return segments.joined(separator: " · ")
    }

    static func statusText(pixelSize: CGSize?, isMain: Bool) -> String {
        let resolution = pixelSize.map {
            "\(Int($0.width.rounded()))×\(Int($0.height.rounded()))"
        }
        guard isMain else { return resolution ?? "" }
        let mainLabel = String(
            localized: "Main", bundle: .appLanguage,
            comment: "Short status suffix marking the main display on the Edit Desk stage."
        )
        return [resolution, mainLabel].compactMap(\.self).joined(separator: " · ")
    }

    /// `productName` is the IORegistry marketing name ("MacBook Pro") when available; Apple
    /// Silicon model identifiers (Mac14,7, Mac15,12…) carry no MacBookPro/MacBookAir prefix,
    /// so the raw `hw.model` prefix only classifies Intel-era fallbacks.
    static func kind(isBuiltin: Bool, localizedName: String, productName: String) -> DisplayKind {
        if isBuiltin {
            let lowered = productName.lowercased()
            if lowered.contains("macbook pro") || productName.hasPrefix("MacBookPro") {
                return .macBookPro
            }
            if lowered.contains("macbook air") || productName.hasPrefix("MacBookAir") {
                return .macBookAir
            }
            return .builtinOther
        }
        let lowered = localizedName.lowercased()
        if lowered.contains("studio display") {
            return .studioDisplay
        }
        if lowered.contains("pro display xdr") {
            return .proDisplayXDR
        }
        return .external
    }

    /// The badge is not bounded by the shell's width, so a longer name would run off a narrow display.
    private static let systemNameLimit = 20

    private static func prefix(for kind: DisplayKind) -> String {
        switch kind {
        case .macBookPro: "MACBOOK PRO"
        case .macBookAir: "MACBOOK AIR"
        case .builtinOther: "BUILT-IN"
        case .studioDisplay: "STUDIO DISPLAY"
        case .proDisplayXDR: "PRO DISPLAY XDR"
        case .external: "EXTERNAL"
        }
    }

    /// Reads live AppKit/CoreGraphics state; the functions above are what the tests exercise.
    @MainActor
    static func presentation(for screen: Screen, refreshRate: Int) -> (badge: String, status: String) {
        let model = model(of: screen)
        // Looked up by ID, not read off `screen.nsScreen`: an NSScreen no display backs traps on the EDR getter.
        let live = NSScreen.screens.first {
            $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == screen.id
        }
        let badge = badgeText(
            kind: model.kind, systemName: model.systemName,
            diagonalInches: screen.diagonalInches, refreshRate: refreshRate,
            // The potential, not the current value: that one stays 1.0 until some app requests EDR.
            isHDR: (live?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1) > 1
        )
        let status = statusText(pixelSize: screen.pixelSize, isMain: CGDisplayIsMain(screen.id) != 0)
        return (badge, status)
    }

    @MainActor
    static func identityText(for screen: Screen) -> String {
        let model = model(of: screen)
        return badgeText(kind: model.kind, systemName: model.systemName, diagonalInches: screen.diagonalInches, refreshRate: nil)
    }

    @MainActor
    private static func model(of screen: Screen) -> (kind: DisplayKind, systemName: String?) {
        var productName = ioPlatformProductName()
        if productName.isEmpty {
            productName = hardwareModelIdentifier()
        }
        let localizedName = screen.nsScreen.localizedName
        let displayKind = kind(
            isBuiltin: CGDisplayIsBuiltin(screen.id) != 0,
            localizedName: localizedName,
            productName: productName
        )
        // An empty `localizedName` leaves `systemName` as a geometry string, which is no model name.
        let renamed = screen.name != screen.systemName && !localizedName.isEmpty
        return (displayKind, renamed ? localizedName : nil)
    }

    /// `product-name` is the marketing name ("MacBook Pro"); absent on older Intel Macs,
    /// which fall back to `hardwareModelIdentifier()`.
    private static func ioPlatformProductName() -> String {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return "" }
        defer { IOObjectRelease(service) }
        guard let property = IORegistryEntryCreateCFProperty(service, "product-name" as CFString, kCFAllocatorDefault, 0),
              let data = property.takeRetainedValue() as? Data else {
            return ""
        }
        return String(bytes: data.prefix(while: { $0 != 0 }), encoding: .utf8) ?? ""
    }

    private static func hardwareModelIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "" }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "" }
        return String(bytes: buffer.prefix(while: { $0 != 0 }), encoding: .utf8) ?? ""
    }
}
