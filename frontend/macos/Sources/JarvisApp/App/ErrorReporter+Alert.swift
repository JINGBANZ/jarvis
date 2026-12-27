import AppKit
import JarvisSession

extension ErrorReporter {
    convenience init() {
        self.init { error, asAlert in
            guard asAlert else { return }
            NSApp.activate(ignoringOtherApps: true) // ghost-mode-allowed: explicit startup failure
            let alert = NSAlert() // ghost-mode-allowed: explicit startup failure
            alert.messageText = error.title
            alert.informativeText = error.message
            alert.alertStyle = .warning
            alert.runModal() // ghost-mode-allowed: explicit startup failure
        }
    }
}
