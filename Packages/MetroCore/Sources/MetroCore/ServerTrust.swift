import CryptoKit
import Foundation
import Security

/// api.wmata.com chains to "Sectigo Public Server Authentication Root R46", a public root that macOS 13 does not
/// ship. This adds that one root as an extra anchor, for that one host. Chain, hostname and expiry are still
/// checked by the system, and every other host uses default handling.
public final class WMATATrust: NSObject, URLSessionTaskDelegate, Sendable {
    static let host = "api.wmata.com"
    static let fingerprint = "7bb647a62aeeac88bf257aa522d01ffea395e0ab45c73f93f65654ec38f25a06"

    static let root: SecCertificate? = {
        guard let url = Bundle.module.url(forResource: "SectigoRootR46", withExtension: "der"), let d = try? Data(contentsOf: url),
              SHA256.hash(data: d).map({ String(format: "%02x", $0) }).joined() == fingerprint else { return nil }
        return SecCertificateCreateWithData(nil, d as CFData)
    }()

    static func accepts(_ trust: SecTrust) -> Bool {
        if SecTrustEvaluateWithError(trust, nil) { return true }
        guard let root else { return false }
        SecTrustSetAnchorCertificates(trust, [root] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, false)
        var error: CFError?
        if SecTrustEvaluateWithError(trust, &error) { return true }
        netLog.error("certificate rejected: \(error.map { CFErrorCopyDescription($0) as String } ?? "unknown", privacy: .public)")
        return false
    }

    public func urlSession(_ s: URLSession, didReceive c: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard c.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, c.protectionSpace.host == Self.host,
              let trust = c.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
        return Self.accepts(trust) ? (.useCredential, URLCredential(trust: trust)) : (.cancelAuthenticationChallenge, nil)
    }

    /// The API key is a custom header, which redirects would carry along, so only same-host HTTPS is followed.
    static func allowsRedirect(to url: URL?) -> Bool { url?.scheme == "https" && url?.host == host }

    public func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? {
        Self.allowsRedirect(to: newRequest.url) ? newRequest : nil
    }
}
