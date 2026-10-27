import Foundation

/// Minimal HTTP seam so tests inject canned responses (no live network in tests).
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

extension URLError {
    /// A dropped, slow or unreachable network (Wi-Fi reconnecting, wake from sleep): worth another attempt after a pause.
    static func isTransient(_ error: Error) -> Bool {
        guard let url = error as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed]
            .contains(url.code)
    }
}

public struct URLSessionTransport: HTTPTransport {
    let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    /// Session for the Anthropic API: long idle timeout for streamed Opus calls.
    public static let llm: URLSessionTransport = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 900
        config.timeoutIntervalForResource = 3600
        return URLSessionTransport(session: URLSession(configuration: config))
    }()

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}
