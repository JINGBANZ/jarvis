import Hummingbird
import JarvisBrainProviders
import JarvisCore

/// The providers Jarvis can use through the user's own subscription, signed in with a browser.
struct SubscriptionsEvent: ServerEvent, ResponseEncodable {
    static let type = "subscriptions"

    struct Action: Encodable { let id: String, title: String, enabled: Bool }

    struct Subscription: Encodable {
        let id: BrainProvider
        let name: String
        /// One sentence about the connection.
        let detail: String
        let tone: String
        let actions: [Action]
    }

    let subscriptions: [Subscription]
}

extension SubscriptionsEvent.Subscription {
    init(_ provider: BrainProvider, _ connection: SubscriptionConnectionState) {
        id = provider
        name = provider.displayName
        detail = connection.detail
        tone = switch connection.tone {
        case .neutral: "neutral"
        case .ready: "ready"
        case .attention: "attention"
        }
        actions = connection.buttons.map { .init(id: $0.action.id, title: $0.title, enabled: $0.isEnabled) }
    }
}

extension SubscriptionConnectionState.Action {
    var id: String {
        switch self {
        case .signIn: "sign_in"
        case .signOut: "sign_out"
        case .retry: "retry"
        case .cancelSignIn: "cancel"
        }
    }
}
