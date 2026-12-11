#if !LITE_BUILD
import Foundation
@testable import LiveWallpaper
import Testing

@Suite("Workshop transport error mapping")
struct WorkshopTransportErrorMappingTests {
    private static let expected: [(URLError.Code, WorkshopQueryError)] = [
        (.cancelled, .cancelled),
        (.timedOut, .timeout),
        (.notConnectedToInternet, .networkUnreachable),
        (.networkConnectionLost, .networkUnreachable),
        (.dnsLookupFailed, .networkUnreachable),
        (.cannotFindHost, .networkUnreachable),
        (.cannotConnectToHost, .networkUnreachable),
        (.secureConnectionFailed, .secureConnectionFailed),
        (.serverCertificateUntrusted, .secureConnectionFailed),
        (.serverCertificateHasBadDate, .secureConnectionFailed),
        (.serverCertificateNotYetValid, .secureConnectionFailed),
        (.serverCertificateHasUnknownRoot, .secureConnectionFailed),
        (.clientCertificateRejected, .secureConnectionFailed),
        (.appTransportSecurityRequiresSecureConnection, .secureConnectionFailed),
        (.badServerResponse, .networkFailure(code: URLError.Code.badServerResponse.rawValue)),
        (.unknown, .networkFailure(code: URLError.Code.unknown.rawValue)),
    ]

    @Test("Every URLError code lands in one Workshop error")
    func everyCodeMapsToOneWorkshopError() {
        for (code, error) in Self.expected {
            #expect(WorkshopQueryError(URLError(code)) == error, "\(code.rawValue)")
        }
    }
}
#endif
