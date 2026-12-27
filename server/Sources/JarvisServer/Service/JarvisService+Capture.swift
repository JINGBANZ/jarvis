import Foundation
import JarvisCore

extension JarvisService {
    /// What a frontend reports about its microphone and recording devices.
    struct CaptureReport: Decodable {
        /// `near` for a headset, `far` for a laptop or desk microphone.
        let microphone: String?
        let recovering: Bool?
        /// Why there is no microphone.
        let unavailable: String?
    }

    func report(_ report: CaptureReport) {
        if let placement = report.microphone {
            microphone.proximity = switch placement {
            case "near": .near
            case "far": .far
            default: .unknown
            }
        }
        if let recovering = report.recovering { audio?.setRecovering(recovering) }
        if let reason = report.unavailable { audio?.onUnavailable?(String(reason.prefix(300))) }
    }

    struct ScreenAnswer: Decodable {
        struct Text: Decodable {
            let text: String
            let source: ScreenTextEvidence.Source
            let coverage: ScreenTextEvidence.Coverage
            let truncated: Bool?
        }

        /// Base64 JPEG. Without one, coaching goes on without a picture.
        let image: String?
        let text: [Text]?
    }

    func answer(_ request: UUID, with answer: ScreenAnswer) throws {
        let snapshot = try answer.image.map { image in
            guard Data(base64Encoded: image)?.starts(with: [0xff, 0xd8, 0xff]) == true else {
                throw APIError.invalid("The screenshot isn't a base64 JPEG.")
            }
            return ScreenSnapshot(imageBase64: image, textEvidence: (answer.text ?? []).map {
                ScreenTextEvidence(text: $0.text, source: $0.source, coverage: $0.coverage, truncated: $0.truncated ?? false)
            })
        }
        guard screen?.answer(request, with: snapshot) == true else {
            throw APIError.notFound("Nothing waits for this screenshot any more.")
        }
    }
}
