import Dispatch
import Foundation
import Hummingbird
import JarvisCore
import Logging

// A helper process that goes away must not take the server with it.
signal(SIGPIPE, SIG_IGN)
umask(0o077)

let jarvis = JarvisService(defaults: UserDefaults(suiteName: "Jarvis")!)
let token = AccessToken()

@MainActor func quit() {
    Task {
        await jarvis.shutDown()
        exit(0)
    }
}

// The frontend holds stdin open for as long as it lives, so nothing is left running when it is gone.
Thread.detachNewThread {
    while !FileHandle.standardInput.availableData.isEmpty {}
    Task { @MainActor in quit() }
}
let termination = [SIGTERM, SIGINT].map { number in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler { MainActor.assumeIsolated { quit() } }
    source.resume()
    return source
}

Task {
    var logger = Logger(label: "jarvis-server", factory: { StreamLogHandler.standardError(label: $0) })
    logger.logLevel = .error
    let server = Application(
        router: makeRouter(jarvis, token: token),
        configuration: .init(address: .hostname("127.0.0.1", port: 0)),
        onServerRunning: { channel in
            // The one line on stdout: where a frontend finds the server.
            let address = #"{"url": "http://127.0.0.1:\#(channel.localAddress!.port!)", "token": "\#(token.value)"}"#
            FileHandle.standardOutput.write(Data("\(address)\n".utf8))
        },
        logger: logger)
    do {
        try await server.run()
    } catch {
        jlog("Jarvis server: \(error)")
        exit(1)
    }
}
// Not `await`: the session's timers need this run loop.
RunLoop.main.run()
