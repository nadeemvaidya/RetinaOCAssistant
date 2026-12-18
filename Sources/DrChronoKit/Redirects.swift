import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Keeps the sign-in on a request that DrChrono redirects to another of its own addresses.
///
/// Some DrChrono addresses answer with a redirect: /api/users/current sends the caller on to
/// /api/users/<id>. The system follows the redirect but leaves the Authorization header behind, so the
/// second request arrives without a sign-in and DrChrono answers 401 - which looks like a lost sign-in
/// although nothing is wrong with it. This puts the header back, and only when the redirect stays on
/// DrChrono over https: the sign-in is never sent anywhere else.
public final class KeepSignInOnRedirect: NSObject, URLSessionTaskDelegate {
    public override init() { super.init() }

    /// A session for calls to DrChrono's API.
    public static func session() -> URLSession {
        URLSession(configuration: .ephemeral, delegate: KeepSignInOnRedirect(), delegateQueue: nil)
    }

    /// Whether a redirect target may be given the sign-in.
    public static func isDrChrono(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return host == "drchrono.com" || host.hasSuffix(".drchrono.com")
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest,
                           completionHandler: @escaping (URLRequest?) -> Void) {
        var next = request
        if next.value(forHTTPHeaderField: "Authorization") == nil,
           Self.isDrChrono(request.url), Self.isDrChrono(task.originalRequest?.url),
           let auth = task.originalRequest?.value(forHTTPHeaderField: "Authorization") {
            next.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        completionHandler(next)
    }
}
