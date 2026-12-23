// An explicit, ephemeral page request. Only the text head is consumed.
// The system browser action is separate and never called as a fallback.
import Foundation
import Network
import Security

@available(iOS 17.0, *)
@MainActor
enum XauPreviewTor {
    private final class Route {
        var current: TorRoute?
        var session: URLSession?
        var revoked = false

        func changed(_ next: TorRoute?) {
            if current != nil, next != current {
                revoked = true
                session?.invalidateAndCancel()
            }
            current = next
        }
    }

    static func configuration(port: UInt16) throws -> URLSessionConfiguration {
        guard port > 0, let port = NWEndpoint.Port(rawValue: port) else { throw TorFailure.unavailable }
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)
        var proxy = ProxyConfiguration(socksv5Proxy: endpoint)
        proxy.allowFailover = false
        let config = URLSessionConfiguration.ephemeral
        config.proxyConfigurations = [proxy]
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        config.httpMaximumConnectionsPerHost = 1
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        return config
    }

    static func request(_ target: XauWebPreview.Target) async throws -> XauWebPreview {
        try Task.checkCancellation()
        let id = UUID()
        let route = Route()
        EmbeddedTor.shared.subscribe(id) { route.changed($0) }
        defer {
            route.session?.invalidateAndCancel()
            EmbeddedTor.shared.unsubscribe(id)
        }
        guard !route.revoked, let approved = route.current else { throw TorFailure.preparing }
        let session = URLSession(configuration: try configuration(port: approved.port),
                                 delegate: XauPreviewDelegate(host: target.host), delegateQueue: nil)
        route.session = session
        let value = try await withTaskCancellationHandler(operation: {
            try await load(target, session: session)
        }, onCancel: { session.invalidateAndCancel() })
        try Task.checkCancellation()
        guard !route.revoked, route.current == approved else { throw TorFailure.revoked }
        return value
    }

    nonisolated private static func load(_ target: XauWebPreview.Target,
                                         session: URLSession) async throws -> XauWebPreview {
        try Task.checkCancellation()
        var request = URLRequest(url: target.url)
        request.httpShouldHandleCookies = false
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("LinkPreview/1", forHTTPHeaderField: "User-Agent")
        let (bytes, result) = try await session.bytes(for: request)
        guard let response = result as? HTTPURLResponse, response.url?.absoluteString == target.id,
              response.statusCode == 200, response.mimeType?.lowercased() == "text/html" else {
            throw PairedFailure.unavailable
        }
        var data = Data()
        data.reserveCapacity(XauWebPreview.maxBytes)
        for try await byte in bytes {
            data.append(byte)
            if data.count >= XauWebPreview.maxBytes { break }
            if byte == 62, data.count >= 7,
               String(decoding: data.suffix(7), as: UTF8.self).lowercased() == "</head>" { break }
        }
        try Task.checkCancellation()
        guard let value = XauWebPreview.parse(data, from: target) else { throw PairedFailure.unavailable }
        return value
    }
}

private final class XauPreviewDelegate: NSObject, URLSessionTaskDelegate {
    private let host: String
    init(host: String) { self.host = host }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host.lowercased() == host, let trust = space.serverTrust,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString)) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }
}
