import Foundation
import JarvisBrainProviders
import JarvisCore

extension JarvisService {
    var subscriptions: SubscriptionsEvent {
        SubscriptionsEvent(subscriptions: BrainProvider.allCases.filter(\.servedByLocalProxy).map {
            .init($0, signIns.connection(for: $0))
        })
    }

    /// Returns the page to open in the browser when signing in.
    func perform(_ actionID: String, for provider: BrainProvider) async throws -> URL? {
        guard let button = signIns.connection(for: provider).buttons.first(where: { $0.action.id == actionID }),
              button.isEnabled else {
            throw APIError(status: .conflict, code: "unavailable", message: "\(provider.displayName) can't do that right now.")
        }
        let (pages, page) = AsyncStream.makeStream(of: URL.self)
        signIns.perform(
            button.action, for: provider,
            openURL: { page.yield($0) },
            willSignOut: { [weak self] in self?.cancelStart(using: $0) })
        guard button.action == .signIn else { return nil }

        let observer = signIns.observe { [signIns] in
            let isSigningIn = signIns.connection(for: provider).buttons.contains { $0.action == .cancelSignIn }
            if !isSigningIn { page.finish() }
        }
        defer { signIns.removeObserver(observer) }
        for await url in pages { return url }
        throw APIError(
            status: .badGateway, code: "sign_in_failed", message: signIns.connection(for: provider).detail)
    }
}
