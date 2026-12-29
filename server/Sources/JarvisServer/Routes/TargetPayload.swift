import JarvisCore

/// One provider and model of the brain route.
struct TargetPayload: Codable, Equatable, Sendable {
    let provider: BrainProvider
    let model: String

    init(_ target: BrainTarget) {
        provider = target.provider
        model = target.modelID
    }

    func target() throws -> BrainTarget {
        guard BrainModelCatalog.model(id: model, for: provider) != nil else {
            throw APIError.invalid("\(provider.displayName) has no model called “\(model)”.")
        }
        return BrainTarget(provider: provider, modelID: model)
    }
}

extension BrainProvider: Codable {}
extension ReasoningEffort: Codable {}
extension CoachingMode: Codable {}
