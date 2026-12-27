import Foundation
import JarvisProcess
import JarvisCore

@MainActor
public final class ReferenceRuntime {
    public let library: ReferenceLibrary
    private let supervisor: ReferenceHelperSupervisor
    private var enabled = false
    private var disabledTools: Set<String> = []
    private var sources: [ReferenceSourceSelection] = []
    private lazy var watcher = ReferenceSourceWatcher { [weak self] in self?.reconcile() }

    public init(home: URL? = nil, launcher: any ProcessLaunching = NativeProcessLauncher()) {
        let bundle = Bundle.main.bundleURL
        let development = Bundle.main.infoDictionary?["JarvisDevelopmentBuild"] as? Bool == true
        let root = home ?? (development
            ? bundle.deletingLastPathComponent().appendingPathComponent(".jarvis/references", isDirectory: true)
            : FileSecretStore().directoryURL.appendingPathComponent("references", isDirectory: true))
        #if os(macOS)
        let helper = bundle.appendingPathComponent("Contents/Resources/ReferenceHelper")
        #else
        let helper = bundle
        #endif
        supervisor = ReferenceHelperSupervisor(bundle: helper, home: root, launcher: launcher)
        library = ReferenceLibrary(supervisor: supervisor)
    }

    #if JARVIS_LIVE_E2E
    public var processIdentifier: Int32? { supervisor.processIdentifier }
    #endif

    public func configure(preferences: BrainPreferences, sources: ReferencePreferences) {
        let disabled = preferences.disabledTools
        configure(enabled: !disabled.contains(searchReferencesTool.name), sources: sources.sources, disabledTools: disabled)
    }

    public func configure(enabled: Bool, sources: [ReferenceSourceSelection], disabledTools: Set<String> = []) {
        self.disabledTools = disabledTools
        self.enabled = enabled
        self.sources = sources
        watcher.watch(enabled ? sources : [], excluding: [supervisor.homeURL])
        reconcile()
    }

    public func reconcile() {
        library.prepare(enabled: enabled, sources: sources.map {
            ReferenceSource(id: $0.id, url: URL(fileURLWithPath: $0.path), isDirectory: $0.isDirectory)
        }, disabledTools: disabledTools)
    }

    public func stop() async {
        watcher.stop()
        library.shutdown()
        await supervisor.stop()
    }
}
