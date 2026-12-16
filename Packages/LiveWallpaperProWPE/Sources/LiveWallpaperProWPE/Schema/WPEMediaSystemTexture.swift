import Foundation

/// The two system texture names the installed corpus actually declares. Any
/// other `type: "system"` name stays unhandled and falls through to the
/// authored placeholder.
public enum WPEMediaSystemTexture: Sendable, Equatable, CaseIterable {
    case thumbnail
    case previousThumbnail

    public init?(bindingName: String) {
        switch bindingName {
        case "$mediaThumbnail": self = .thumbnail
        case "$mediaPreviousThumbnail": self = .previousThumbnail
        default: return nil
        }
    }
}
