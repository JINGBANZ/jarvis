import Foundation
import Hummingbird

struct ServerContext: RequestContext {
    var coreContext: CoreRequestContextStorage
    /// Room for a screenshot of a large display.
    let maxUploadSize = 32 << 20

    init(source: Source) { coreContext = .init(source: source) }

    var requestDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    var responseEncoder: JSONEncoder { .wire }
}

extension JSONEncoder {
    /// `snake_case` names, one line per value.
    static var wire: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        return encoder
    }
}
