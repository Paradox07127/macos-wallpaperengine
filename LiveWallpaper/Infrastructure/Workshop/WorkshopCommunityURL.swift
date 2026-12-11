#if !LITE_BUILD
import Foundation

enum WorkshopCommunityURL {
    private static let host = "steamcommunity.com"

    static func item(itemID: UInt64) -> URL {
        URL(string: "https://\(host)/sharedfiles/filedetails/?id=\(itemID)")!
    }

    /// `steamID` is a SteamID64 from Steam's own payload; it goes through
    /// `URLComponents` so a malformed value cannot break out of the path.
    static func creatorWorkshop(steamID: String) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/profiles/\(steamID)/myworkshopfiles/"
        components.queryItems = [URLQueryItem(name: "appid", value: String(WorkshopQueryService.wallpaperEngineAppID))]
        return components.url!
    }
}
#endif
