import Foundation
import Synchronization

/// Stops an API key from following a redirect to another server.
///
/// `HTTPClientTransport` drops `Authorization` and cookies when a redirect leaves the origin,
/// but it cannot know that a header such as `X-API-Key` is a credential, and URLSession copies
/// it to the new request. This protocol claims exactly those requests and fails them.
final class RedirectGuard: URLProtocol {
    private struct Credential: Hashable {
        let header: String
        let value: String
    }

    /// The origins each credential was configured for.
    private static let origins = Mutex<[Credential: Set<String>]>([:])

    static func protect(header: String, value: String, for url: URL) {
        let credential = Credential(header: header.lowercased(), value: value)
        origins.withLock { _ = $0[credential, default: []].insert(origin(of: url)) }
    }

    private static func isLeaving(_ request: URLRequest) -> Bool {
        guard let url = request.url, let headers = request.allHTTPHeaderFields else { return false }
        let target = origin(of: url)
        return origins.withLock { origins in
            headers.contains { name, value in
                guard let allowed = origins[Credential(header: name.lowercased(), value: value)]
                else { return false }
                return !allowed.contains(target)
            }
        }
    }

    private static func origin(of url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(url.host()?.lowercased() ?? ""):\(port)"
    }

    override class func canInit(with request: URLRequest) -> Bool { isLeaving(request) }
    override class func canInit(with task: URLSessionTask) -> Bool {
        task.currentRequest.map(isLeaving) ?? false
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: CredentialRedirectError())
    }
    override func stopLoading() {}
}

struct CredentialRedirectError: LocalizedError {
    var errorDescription: String? {
        "The server redirected to another address. The request was stopped so your credentials are not sent there."
    }
}
