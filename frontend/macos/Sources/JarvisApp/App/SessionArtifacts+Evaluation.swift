import Foundation
import JarvisEvaluation
import JarvisSession

extension SessionArtifacts {
    func evaluationSource(for session: URL) -> EvaluationSource {
        EvaluationSource.resolve(
            isDevelopmentBuild: Bundle.main.infoDictionary?["JarvisDevelopmentBuild"] as? Bool == true,
            bundleURL: Bundle.main.bundleURL,
            sessionID: session.lastPathComponent,
            currentVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
    }
}
