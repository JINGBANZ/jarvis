import JarvisCore
import Synchronization

/// Where the frontend says its microphone is. Transcribers ask from their own threads.
final class MicrophonePlacement: Sendable {
    private let current = Mutex(MicProximity.unknown)

    var proximity: MicProximity {
        get { current.withLock { $0 } }
        set { current.withLock { $0 = newValue } }
    }
}
