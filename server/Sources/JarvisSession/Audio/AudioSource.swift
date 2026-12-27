import Foundation
import JarvisCore

/// Delivery closures are fixed at construction so a real-time producer can hold them as `let`s read
/// from its audio thread.
public protocol AudioSource: AnyObject, Sendable {
    /// Nil on success, else a human-readable reason.
    func start() -> String?
    func stop()
    var onUnavailable: (@Sendable (String) -> Void)? { get set }
    /// True while the source owns a bounded recovery incident, false once it recovers.
    var onRecoveryStateChange: (@Sendable (Bool) -> Void)? { get set }
}

/// For each chunk the source calls the captured closure before the clean one, with the same
/// sequence number, as the continuity witness expects.
public struct AudioDelivery: Sendable {
    public let onMicCaptured: @Sendable (UInt64, Int, TimeInterval) -> Void
    public let onSystemCaptured: @Sendable (UInt64, Int, TimeInterval) -> Void
    public let onMicClean: @Sendable (Data, UInt64, TimeInterval) -> Void
    public let onSystem: @Sendable (Data, UInt64, TimeInterval) -> Void
    public let onMicSpeechEvent: @Sendable (LocalSpeechEvent, UInt64) -> Void
    public let onSystemSpeechEvent: @Sendable (LocalSpeechEvent, UInt64) -> Void
}

/// `TimeInterval?`: local turn-detection silence duration, nil when the model detects turns.
public typealias MakeAudioSource =
    (TranscriptionAudioFormat, TimeInterval?, AudioDelivery) -> any AudioSource
