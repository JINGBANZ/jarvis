import Hummingbird
import JarvisCore

struct KeyVerdict: ResponseEncodable {
    /// `accepted`, `rejected`, or `unknown` when the vendor gave no answer about the key.
    let verdict: String
    let message: String

    init(_ verdict: CredentialCheck.Verdict, for credential: Credential) {
        self.verdict = switch verdict {
        case .accepted: "accepted"
        case .rejected: "rejected"
        case .inconclusive: "unknown"
        }
        message = CredentialCheck.statusText(verdict, for: credential)
    }
}
