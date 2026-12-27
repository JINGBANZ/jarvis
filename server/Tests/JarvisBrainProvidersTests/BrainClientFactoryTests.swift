import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import JarvisCore
@testable import JarvisBrainProviders

@Suite struct BrainClientFactoryTests {
    /// The coach's request, then the summarizer's.
    func requests(
        for target: BrainTarget,
        keys: [Credential: String] = [.openAIAPIKey: "sk-openai"],
        effort: ReasoningEffort = .none,
        saveConversations: Bool = false
    ) async throws -> (coach: URLRequest, summarizer: URLRequest) {
        let captured = CapturedRequests()
        let factory = BrainClientFactory(
            keys: keys,
            proxyEndpoint: .init(baseURL: URL(string: "http://127.0.0.1:4555")!, key: "launch-key"),
            traffic: nil,
            saveConversations: saveConversations,
            send: sending { request in
                captured.append(request)
                let reply = request.url?.path.hasSuffix("/v1/messages") == true
                    ? #"{"type":"message","content":[],"stop_reason":"end_turn"}"#
                    : #"{"output":[]}"#
                return (Data(reply.utf8),
                        HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil))
            })
        let clients = factory.makeClients(for: target, effort: effort)
        _ = try await clients.coach.respond(
            messages: [.user("hi")], tools: coachTools, toolChoice: .required)
        _ = try await clients.summarizer.respond(messages: [.user("summarize")], tools: [])
        let sent = captured.values
        try #require(sent.count == 2)
        return (sent[0], sent[1])
    }

    func body(_ request: URLRequest) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
    }

    @Test func openAITargetsCallOpenAIWithTheSavedKey() async throws {
        let sent = try await requests(for: BrainTarget(provider: .openAI, modelID: "gpt-6.2-astra"))
        #expect(sent.coach.url == BrainProviderDescriptor.openAIResponsesEndpoint)
        #expect(sent.coach.value(forHTTPHeaderField: "Authorization") == "Bearer sk-openai")
        #expect(try body(sent.coach)["model"] as? String == "gpt-6.2-astra")
        #expect((try body(sent.coach)["reasoning"] as? [String: Any])?["effort"] as? String == "low")
        #expect(try body(sent.coach)["store"] as? Bool == false)
        #expect(try body(sent.coach)["stream"] as? Bool == true)
        #expect(sent.coach.timeoutInterval == BrainWorkloadTimeout.liveCoaching)
        #expect(try body(sent.summarizer)["model"] as? String == "gpt-5.4-mini")
        #expect(try body(sent.summarizer)["stream"] == nil, "the summarizer's reply is read whole")
        #expect(sent.summarizer.timeoutInterval == BrainWorkloadTimeout.historyCompaction)
    }

    @Test(arguments: BrainProvider.allCases, [false, true])
    func storageChoiceReachesBothClientsWithoutChangingSubscriptionPolicies(
        provider: BrainProvider, save: Bool
    ) async throws {
        let target = BrainTarget(provider: provider, modelID: BrainModelCatalog.defaultModel(for: provider).id)
        let sent = try await requests(for: target, saveConversations: save)
        for request in [sent.coach, sent.summarizer] {
            let payload = try body(request)
            switch provider {
            case .openAI, .gemini: #expect(payload["store"] as? Bool == save)
            case .codexSubscription: #expect(payload["store"] as? Bool == false)
            case .claudeSubscription: #expect(payload["store"] == nil)
            }
        }
    }

    @Test func subscriptionTargetsCallTheHelperWithTheLaunchKey() async throws {
        let codex = try await requests(
            for: BrainTarget(provider: .codexSubscription, modelID: "gpt-5.5"))
        #expect(codex.coach.url?.absoluteString == "http://127.0.0.1:4555/v1/responses")
        #expect(codex.coach.value(forHTTPHeaderField: "Authorization") == "Bearer launch-key")
        #expect(try body(codex.coach)["store"] as? Bool == false)
        #expect(try body(codex.coach)["stream"] as? Bool == true)
        #expect(try body(codex.coach)["tool_choice"] as? String == "required")
        // The eager field is Anthropic's; the Responses route streams arguments as they are.
        #expect((try body(codex.coach)["tools"] as? [[String: Any]])?
            .allSatisfy { $0["eager_input_streaming"] == nil } == true)
        #expect(try body(codex.summarizer)["model"] as? String == "gpt-5.5")
    }

    /// Claude takes Anthropic's own route on the helper, on the coach and the summarizer alike.
    @Test func claudeTargetsCallTheHelpersMessagesRoute() async throws {
        let claude = try await requests(
            for: BrainTarget(provider: .claudeSubscription, modelID: "claude-opus-5"))
        #expect(claude.coach.url?.absoluteString == "http://127.0.0.1:4555/v1/messages")
        #expect(claude.coach.value(forHTTPHeaderField: "Authorization") == "Bearer launch-key")
        #expect(claude.coach.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        let coach = try body(claude.coach)
        #expect(coach["model"] as? String == "claude-opus-5")
        #expect(coach["store"] == nil && coach["strict"] == nil)
        #expect(coach["stream"] as? Bool == true)
        // Anthropic holds each tool argument until it is whole unless the tool asks for eager streaming.
        #expect((coach["tools"] as? [[String: Any]])?.allSatisfy { $0["eager_input_streaming"] as? Bool == true } == true)
        let choice = coach["tool_choice"] as? [String: Any]
        #expect(choice?["type"] as? String == "auto")
        #expect(choice?["disable_parallel_tool_use"] as? Bool == true)
        #expect((coach["thinking"] as? [String: Any])?["type"] as? String == "adaptive")
        #expect((coach["output_config"] as? [String: Any])?["effort"] as? String == "low")   // the floor
        #expect(coach["max_tokens"] as? Int == ReasoningEffort.low.maxOutputTokens)

        #expect(claude.summarizer.url?.absoluteString == "http://127.0.0.1:4555/v1/messages")
        let summarizer = try body(claude.summarizer)
        #expect(summarizer["model"] as? String == "claude-haiku-5-5")
        #expect(summarizer["tools"] == nil && summarizer["tool_choice"] == nil)
        #expect(summarizer["thinking"] == nil && summarizer["output_config"] == nil)
        #expect(summarizer["stream"] == nil)
        #expect(summarizer["max_tokens"] as? Int == 2_048)
    }

    @Test(arguments: ["gemini-3.8-flash", "gemini-4-hydrogen", "gemini-4-neon", "gemini-4-carbon", "gemini-4-argon"])
    func geminiTargetsCallGoogleWithTheGeminiKey(modelID: String) async throws {
        let sent = try await requests(
            for: BrainTarget(provider: .gemini, modelID: modelID),
            keys: [.openAIAPIKey: "sk-openai", .geminiAPIKey: "AIzaTestKey"])
        #expect(sent.coach.url == BrainProviderDescriptor.geminiInteractionsEndpoint)
        #expect(sent.coach.value(forHTTPHeaderField: "x-goog-api-key") == "AIzaTestKey")
        #expect(sent.coach.value(forHTTPHeaderField: "Authorization") == nil)
        let config = try body(sent.coach)["generation_config"] as? [String: Any]
        #expect(try body(sent.coach)["model"] as? String == modelID)
        #expect(config?["thinking_level"] as? String == "low")
        #expect(try body(sent.coach)["stream"] == nil, "Gemini delivers a call whole, so it is never streamed")
        #expect(try body(sent.summarizer)["model"] as? String == "gemini-3.5-flash-lite")
        #expect(try body(sent.summarizer)["tools"] == nil)
    }
}
