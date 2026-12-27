import Foundation
import Hummingbird
import JarvisCore

/// The routes in `API.md`, in its order.
func makeRouter(_ jarvis: JarvisService, token: AccessToken) -> Router<ServerContext> {
    let router = Router(context: ServerContext.self)
    router.add(middleware: UniformErrors())
    router.add(middleware: token)

    router.get("health") { _, _ in HTTPResponse.Status.noContent }
    router.get("events") { _, _ in
        let lines = await jarvis.listen()
        return Response(status: .ok, headers: [.contentType: "application/x-ndjson"], body: .init { writer in
            for await line in lines { try await writer.write(line) }
            try await writer.finish(nil)
        })
    }

    addSessionRoutes(router.group("session"), jarvis)
    addSettingsRoutes(router, jarvis)
    addSubscriptionRoutes(router.group("subscriptions"), jarvis)
    addHistoryRoutes(router.group("sessions"), jarvis)
    return router
}

private func addSessionRoutes(_ session: RouterGroup<ServerContext>, _ jarvis: JarvisService) {
    session.post { request, context in
        var request = request
        if try await request.collectBody(upTo: 1 << 10).readableBytes > 0 {
            await jarvis.report(try await request.decode(as: JarvisService.CaptureReport.self, context: context))
        }
        await jarvis.start()
        return HTTPResponse.Status.accepted
    }
    session.delete { _, _ in
        await jarvis.stop(reason: .stoppedByUser)
        return HTTPResponse.Status.noContent
    }
    session.post("audio/:stream") { request, context in
        guard let stream = PostedAudioSource.Stream(rawValue: try context.parameters.require("stream")) else {
            throw APIError.notFound("The streams are “me” and “them”.")
        }
        // Speech is placed in the conversation by this time, so another clock would scramble it.
        guard let at = request.uri.queryParameters.get("at", as: Double.self),
              abs(at - Date().timeIntervalSince1970) < 60 else {
            throw APIError.invalid("“at” must be the Unix time of the first sample.")
        }
        let body = try await request.body.collect(upTo: 1 << 20)
        guard body.readableBytes.isMultiple(of: 2) else { throw APIError.invalid("Samples have two bytes each.") }
        guard let audio = await jarvis.audio else { throw APIError.noSession }
        let samples = body.withUnsafeReadableBytes { bytes in
            stride(from: 0, to: bytes.count, by: 2).map { bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self).littleEndian }
        }
        await audio.receive(samples, at: at, from: stream)
        return HTTPResponse.Status.noContent
    }
    session.post("capture") { request, context in
        await jarvis.report(try await request.decode(as: JarvisService.CaptureReport.self, context: context))
        return HTTPResponse.Status.noContent
    }
    session.post("ask") { request, context in
        struct Question: Decodable { let kind: String }
        let shortcut: CoachingShortcut = switch try await request.decode(as: Question.self, context: context).kind {
        case "hint": .hint
        case "explanation": .explainMore
        case "code": .showCode
        case let kind: throw APIError.invalid("Jarvis can't be asked for “\(kind)”.")
        }
        guard await jarvis.composition.isLive else { throw APIError.noSession }
        await jarvis.composition.requestShortcut(shortcut)
        return HTTPResponse.Status.accepted
    }
    session.post("screens/:id") { request, context in
        let id = try context.parameters.require("id", as: UUID.self)
        try await jarvis.answer(id, with: try await request.decode(as: JarvisService.ScreenAnswer.self, context: context))
        return HTTPResponse.Status.noContent
    }
}

private func addSettingsRoutes(_ router: Router<ServerContext>, _ jarvis: JarvisService) {
    router.get("settings") { _, _ in await jarvis.settings }
    router.patch("settings") { request, context in
        try await jarvis.change(try await request.decode(as: SettingsPatch.self, context: context))
    }
    router.get("catalog") { _, _ in CatalogPayload.current() }

    struct Key: Decodable { let key: String? }
    let credential = router.group("credentials/:id")
    credential.put { request, context in
        let key = try await request.decode(as: Key.self, context: context).key ?? ""
        try await jarvis.save(key: key, for: try context.credential())
        return HTTPResponse.Status.noContent
    }
    credential.post("check") { request, context in
        let key = try await request.decode(as: Key.self, context: context).key
        return try await jarvis.check(key: key, for: try context.credential())
    }
    credential.post("adopt") { _, context in
        await jarvis.adopt(try context.credential())
        return HTTPResponse.Status.noContent
    }
}

/// The page to open in the browser, when signing in.
private struct SignInPage: ResponseEncodable { let page: URL? }

private func addSubscriptionRoutes(_ subscriptions: RouterGroup<ServerContext>, _ jarvis: JarvisService) {
    subscriptions.get { _, _ in await jarvis.subscriptions }
    subscriptions.post("refresh") { _, _ in
        await jarvis.signIns.refresh(replacingPending: true)
        return HTTPResponse.Status.accepted
    }
    subscriptions.post(":id/:action") { _, context in
        guard let provider = BrainProvider(rawValue: try context.parameters.require("id")), provider.servedByLocalProxy else {
            throw APIError.notFound("There is no such subscription.")
        }
        return SignInPage(page: try await jarvis.perform(try context.parameters.require("action"), for: provider))
    }
}

private func addHistoryRoutes(_ sessions: RouterGroup<ServerContext>, _ jarvis: JarvisService) {
    sessions.get { _, _ in await jarvis.history() }
    sessions.delete { _, _ in
        await jarvis.clearHistory()
        return HTTPResponse.Status.noContent
    }
    sessions.get(":id") { _, context in try await jarvis.activity(in: try context.parameters.require("id")) }
    sessions.get(":id/export") { _, context in try await jarvis.export(try context.parameters.require("id")) }
    sessions.get(":id/images/:name") { _, context in
        let image = try await jarvis.image(try context.parameters.require("name"), in: try context.parameters.require("id"))
        return Response(status: .ok, headers: [.contentType: "image/jpeg"], body: .init(byteBuffer: ByteBuffer(bytes: image)))
    }
}

private extension ServerContext {
    func credential() throws -> Credential {
        guard let credential = Credential(rawValue: try parameters.require("id")) else {
            throw APIError.notFound("There is no such key.")
        }
        return credential
    }
}
