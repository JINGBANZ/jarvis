import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension URLRequest {
    /// In a debug build, `JARVIS_FAKE_PROVIDER=8123` lets a program on that port of this machine answer
    /// for every provider, so the app runs and is tested without a key. A port and not an address: a
    /// saved key must not leave for anywhere else.
    public var allowingFakeProvider: URLRequest {
        #if DEBUG
        guard let port = ProcessInfo.processInfo.environment["JARVIS_FAKE_PROVIDER"].flatMap(Int.init),
              let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return self }
        parts.scheme = parts.scheme == "wss" ? "ws" : "http"
        parts.host = "127.0.0.1"
        parts.port = port
        var request = self
        request.url = parts.url
        return request
        #else
        return self
        #endif
    }
}
