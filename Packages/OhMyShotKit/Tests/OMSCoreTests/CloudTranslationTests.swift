import Foundation
import Testing
@testable import OMSCore

/// Translating text with a cloud model (Docs/ocr.md › Translation with a cloud model): what goes in each request, and
/// how the translations are read back by index from whatever the model answered.
struct CloudTranslationTests {
    private let batch: [(index: Int, text: String)] = [(0, "Open"), (1, "Free"), (2, "Plan")]

    @Test func textsGoInIndexOrderAFewDozenOrAPageAtATime() {
        let blanks = CloudTranslation.batches(of: [2: "b", 0: "a", 1: "  \n"])
        #expect(blanks.map { $0.map(\.index) } == [[0, 2]])

        let labels = Dictionary(uniqueKeysWithValues: (0..<41).map { ($0, "Label \($0)") })
        #expect(CloudTranslation.batches(of: labels).map(\.count) == [40, 1])

        let long = String(repeating: "a", count: 1_500)
        let longer = String(repeating: "b", count: 2_500)
        let pages = CloudTranslation.batches(of: [0: long, 1: String(repeating: "c", count: 600), 2: "d", 3: longer, 4: "e"])
        // A text that would take a request past its length starts the next; one longer than that goes alone.
        #expect(pages.map { $0.map(\.index) } == [[0], [1, 2], [3], [4]])
    }

    @Test func thePromptAsksForTheLanguageAndCarriesTheTextsByIndex() throws {
        let prompt = try CloudTranslation.prompt(for: [(3, "Open \"Settings\""), (7, "Line one\nline two")], into: "zh-Hans")
        #expect(prompt.contains("into Chinese, Simplified (zh-Hans)."))
        #expect(prompt.contains("Answer with only a JSON array"))
        let list = try #require(prompt.split(separator: "\n\n").last)
        let items = try #require(try JSONSerialization.jsonObject(with: Data(list.utf8)) as? [[String: Any]])
        #expect(items.map { $0["i"] as? Int } == [3, 7])
        #expect(items.map { $0["text"] as? String } == ["Open \"Settings\"", "Line one\nline two"])
        #expect(CloudTranslation.instruction(into: "ja").contains("into Japanese (ja)."))
    }

    @Test func thePromptNamesTheLanguageTheTextsAreInWhenThePersonSaid() throws {
        let said = try CloudTranslation.prompt(for: [(0, "Pain")], from: "fr", into: "zh-Hans")
        #expect(said.hasPrefix("Translate each text in the JSON array below from French (fr) into Chinese, Simplified (zh-Hans)."))
        let detected = try CloudTranslation.prompt(for: [(0, "Pain")], into: "zh-Hans")
        #expect(detected.hasPrefix("Translate each text in the JSON array below into Chinese, Simplified (zh-Hans)."))
    }

    @Test func translationsAreFoundWhereverTheAnswerPutsThem() throws {
        let plain = #"[{"i":0,"text":"打开"},{"i":1,"text":"免费"},{"i":2,"text":"套餐"}]"#
        #expect(try CloudTranslation.translations(in: plain, of: batch) == [0: "打开", 1: "免费", 2: "套餐"])
        let fenced = "Here they are:\n```json\n\(plain)\n```\nLet me know if you need more."
        #expect(try CloudTranslation.translations(in: fenced, of: batch) == [0: "打开", 1: "免费", 2: "套餐"])
        let wrapped = #"{"translations":[{"index":"0","translation":"打开"},{"id":1.0,"text":" 免费 "}]}"#
        #expect(try CloudTranslation.translations(in: wrapped, of: batch) == [0: "打开", 1: "免费"])
        #expect(try CloudTranslation.translations(in: #"{"0":"打开","2":"套餐"}"#, of: batch) == [0: "打开", 2: "套餐"])
        // Without their indices, one for each text: in the texts' order.
        #expect(try CloudTranslation.translations(in: #"["打开","免费","套餐"]"#, of: batch) == [0: "打开", 1: "免费", 2: "套餐"])
        #expect(try CloudTranslation.translations(in: #"[{"text":"打开"},{"text":"免费"},{"text":"套餐"}]"#, of: batch) == [0: "打开", 1: "免费", 2: "套餐"])
        // An item alone, without its index, answers the one text asked.
        #expect(try CloudTranslation.translations(in: #"{"translation":"打开"}"#, of: [(5, "Open")]) == [5: "打开"])
        // Braces and line breaks inside a translation are its own.
        #expect(try CloudTranslation.translations(in: #"[{"i":2,"text":"{name} 的\n套餐"}]"#, of: batch) == [2: "{name} 的\n套餐"])
    }

    @Test func onlyTheIndicesAskedForAreTakenEachOnce() throws {
        let answer = #"[{"i":0,"text":"打开"},{"i":0,"text":"开"},{"i":7,"text":"别的"},{"i":1,"text":"  "},{"i":2,"text":42},{"i":true,"text":"套餐"}]"#
        #expect(try CloudTranslation.translations(in: answer, of: batch) == [0: "打开"])
    }

    @Test func malformedOrExtraRowsNeverShiftPositionalTranslations() throws {
        let batch = [(3, "one"), (12, "two")]
        for answer in [
            #"[{"text":"first"},{"i":true,"text":"bad"},{"text":"third"}]"#,
            #"[{"text":"first"},null,{"text":"third"}]"#,
            #"[{"text":"first"},{"text":"second"},{"text":"third"}]"#,
            #"[{"text":"first"}]"#,
        ] {
            #expect(throws: CloudReadingError.noTranslation) { try CloudTranslation.translations(in: answer, of: batch) }
        }
        let partial = #"[{"text":"first"},{"i":true,"text":"bad"},{"i":12,"text":"second"}]"#
        #expect(try CloudTranslation.translations(in: partial, of: batch) == [12: "second"])
    }

    @Test func namedTranslationsTakePrecedenceAndAnonymousArraysMustBeUnambiguous() throws {
        let batch = [(3, "one"), (12, "two")]
        for answer in [
            #"{"source":["one","two"],"translations":["uno","dos"]}"#,
            #"{"translations":["uno","dos"],"source":["one","two"]}"#,
            #"Here: {"source":["one","two"],"translations":{"3":"uno","12":"dos"}}"#,
            #"{"answer":["uno","dos"]}"#,
            #"{"source":["one","two"],"3":"uno","12":"dos"}"#,
        ] {
            #expect(try CloudTranslation.translations(in: answer, of: batch) == [3: "uno", 12: "dos"])
        }
        for answer in [
            #"{"source":["one","two"],"other":["uno","dos"]}"#,
            #"{"translations":null,"source":["one","two"]}"#,
            #"Here: {"translations":null,"source":["one","two"]}"#,
            #"{"source":[{"i":3,"text":"one"}],"info":[{"i":12,"text":"two"}]}"#,
        ] {
            #expect(throws: CloudReadingError.noTranslation) { try CloudTranslation.translations(in: answer, of: batch) }
        }
    }

    @Test func orderedProvidersKeepSparseIndicesAndRequireOneAnswerPerText() throws {
        let batch = [(3, "one"), (12, "two")]
        #expect(try CloudTranslation.ordered([" ", " dos\n"], for: batch) == [12: "dos"])
        #expect(throws: CloudReadingError.unexpectedAnswer) { try CloudTranslation.ordered(["uno"], for: batch) }
        #expect(throws: CloudReadingError.noTranslation) { try CloudTranslation.ordered([" ", "\n"], for: batch) }
        #expect(try CloudTranslation.ordered([], for: []).isEmpty)
    }

    @Test func anAnswerCutShortKeepsTheTranslationsWholeBeforeTheCut() throws {
        let cut = #"[{"i":0,"text":"打开"},{"i":1,"text":"免费"},{"i":2,"text":"套"#
        #expect(try CloudTranslation.translations(in: cut, of: batch) == [0: "打开", 1: "免费"])
        let one = #"[{"i":0,"text":"打开"},{"i":1,"text":"免"#
        #expect(try CloudTranslation.translations(in: one, of: batch) == [0: "打开"])
        // Inside an object, and with braces and quotes inside a translation.
        let wrapped = #"{"translations":[{"i":0,"text":"打开"},{"i":1,"text":"{plan} \"免"},{"i":2,"text":"套"#
        #expect(try CloudTranslation.translations(in: wrapped, of: batch) == [0: "打开", 1: #"{plan} "免"#])
    }

    @Test func anAnswerWithNoTranslationIsSaid() {
        for answer in ["", "Sorry, I can’t help with that.", #"["打开","免费"]"#, #"[{"i":9,"text":"打开"}]"#, #"{"error":"busy"}"#, #"{"translation":"打开"}"#] {
            #expect(throws: CloudReadingError.noTranslation, "\(answer)") { try CloudTranslation.translations(in: answer, of: batch) }
        }
        // Indices given that can't be read don't fall back to the texts' order.
        let unreadable = #"[{"i":true,"text":"打开"},{"i":1.5,"text":"免费"},{"id":"plan","text":"套餐"}]"#
        #expect(throws: CloudReadingError.noTranslation) { try CloudTranslation.translations(in: unreadable, of: batch) }
        #expect(throws: CloudReadingError.noTranslation) { try CloudTranslation.translations(in: #"{"i":"one","translation":"打开"}"#, of: [(5, "Open")]) }
    }
}

struct CloudReaderTranslationTests {
    @Test func deepLTakesTheTextsAsAListAndAnswersInTheirOrder() async throws {
        let host = "deepl-translation.test"
        let model = Self.deepL(at: host)
        let secrets = InMemorySecretStore()
        try CloudStubProtocol.keyed(model, "test:fx", in: secrets)
        let resources = ActiveResources()
        CloudStubProtocol.install(host: host, .init(status: 200, body: #"{"translations":[{"text":"打开"},{"text":"关闭"}]}"#))
        let result = try await CloudStubProtocol.reader(secrets, resources).translate([2: "Close", 0: "Open"], into: "zh-Hans", with: model)
        #expect(result == [0: "打开", 2: "关闭"])
        let sent = try #require(CloudStubProtocol.requests(host: host).first)
        #expect(sent.request.url?.path == "/v2/translate")
        #expect(sent.request.value(forHTTPHeaderField: "Authorization") == "DeepL-Auth-Key test:fx")
        let body = try CloudStubProtocol.json(sent.body)
        #expect(body["text"] as? [String] == ["Open", "Close"])
        #expect(body["target_lang"] as? String == "zh-Hans")
        #expect(body["preserve_formatting"] as? Bool == true)
        #expect(resources.isIdle)

        // English and Portuguese are asked for by variant.
        #expect(CloudReader.deepLTarget("en") == "EN-US")
        #expect(CloudReader.deepLTarget("pt") == "PT-BR")
        #expect(CloudReader.deepLTarget("ja") == "ja")
    }

    @Test func deepLIsToldTheLanguageTheTextsAreInByItsBaseCodeOnlyWhenThePersonSaid() async throws {
        let host = "deepl-source.test"
        let model = Self.deepL(at: host)
        let secrets = InMemorySecretStore()
        try CloudStubProtocol.keyed(model, "test:fx", in: secrets)
        CloudStubProtocol.install(host: host, .init(status: 200, body: #"{"translations":[{"text":"面包"}]}"#))
        let reader = CloudStubProtocol.reader(secrets, ActiveResources())
        _ = try await reader.translate([0: "Pain"], from: "fr", into: "zh-Hans", with: model)
        _ = try await reader.translate([0: "麵包"], from: "zh-Hant", into: "en", with: model)
        _ = try await reader.translate([0: "Pain"], into: "zh-Hans", with: model)
        let bodies = try CloudStubProtocol.requests(host: host).map { try CloudStubProtocol.json($0.body) }
        #expect(bodies.map { $0["source_lang"] as? String } == ["FR", "ZH", nil])
        #expect(bodies.map { $0["target_lang"] as? String } == ["zh-Hans", "EN-US", "zh-Hans"])
        // A variant is told by its base code alone, the only form DeepL takes for a source.
        #expect(CloudReader.deepLSource("pt-BR") == "PT")
        #expect(CloudReader.deepLSource("en") == "EN")
        #expect(CloudReader.deepLSource("zh-Hans") == "ZH")
    }

    @Test func deepLsErrorsAndShortAnswersFailTheTranslation() async throws {
        let host = "deepl-errors.test"
        let model = Self.deepL(at: host)
        let secrets = InMemorySecretStore()
        try CloudStubProtocol.keyed(model, "test", in: secrets)
        CloudStubProtocol.install(host: host, .init(status: 200, body: #"{"translations":[{"text":"一"}]}"#))
        await #expect(throws: CloudReadingError.unexpectedAnswer) {
            try await CloudStubProtocol.reader(secrets, ActiveResources()).translate([0: "one", 1: "two"], into: "ja", with: model)
        }
        // An answer that translates nothing fails too, so this Mac translates instead.
        CloudStubProtocol.install(host: host, .init(status: 200, body: #"{"translations":[{"text":" "}]}"#))
        await #expect(throws: CloudReadingError.noTranslation) {
            try await CloudStubProtocol.reader(secrets, ActiveResources()).translate([0: "Hello"], into: "ja", with: model)
        }
        // A used-up quota is DeepL's 456.
        CloudStubProtocol.install(host: host, .init(status: 456, body: #"{"message":"Quota exceeded"}"#))
        await #expect(throws: CloudReadingError.rateLimited("Quota exceeded")) {
            try await CloudStubProtocol.reader(secrets, ActiveResources()).translate([0: "Hello"], into: "de", with: model)
        }
    }

    @Test func deepLChecksAKeyWithItsUsage() async throws {
        let host = "deepl-usage.test"
        let model = Self.deepL(at: host)
        let secrets = InMemorySecretStore()
        try CloudStubProtocol.keyed(model, "test:fx", in: secrets)
        CloudStubProtocol.install(host: host, .init(status: 200, body: #"{"character_count":1200,"character_limit":500000}"#))
        let usage = try await CloudStubProtocol.reader(secrets, ActiveResources()).deepLUsage(with: model)
        #expect(usage.characterCount == 1200 && usage.characterLimit == 500_000 && usage.isLimited)
        let sent = try #require(CloudStubProtocol.requests(host: host).first)
        #expect(sent.request.url?.path == "/v2/usage")
        #expect(sent.request.httpMethod == "GET")
        #expect(sent.request.value(forHTTPHeaderField: "Authorization") == "DeepL-Auth-Key test:fx")
    }

    private static func deepL(at host: String) -> CloudModel {
        var model = CloudModel.Preset.deepL.makeModel()
        model.address = "https://\(host)"
        return model
    }

    /// A Chat Completions stream of `text`.
    private static func chatStream(_ text: String) -> String {
        """
        data: \(CloudStubProtocol.encoded(["model": "deepseek-chat", "choices": [["delta": ["content": text]]]]))

        data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

        data: [DONE]

        """
    }

    @Test func anthropicRequestsCarryTheKeyAndOnlyTheText() async throws {
        let host = "translate-anthropic.test"
        let secrets = InMemorySecretStore()
        let resources = ActiveResources()
        let model = CloudModel(kind: .anthropic, name: "Claude", address: "https://\(host)", model: "claude-opus-5-5")
        try CloudStubProtocol.keyed(model, "sk-ant-test", in: secrets)
        CloudStubProtocol.install(host: host, .init(status: 200, body: CloudStubProtocol.messagesStream(#"```json\n[{"i":0,"text":"打开设置"},{"i":4,"text":"免费"}]\n```"#), cuts: [40, 200]))

        let translations = try await CloudStubProtocol.reader(secrets, resources).translate([0: "Open Settings", 4: "Free", 9: " "], into: "zh-Hans", with: model)
        #expect(translations == [0: "打开设置", 4: "免费"])
        #expect(resources.isIdle)

        let sent = try #require(CloudStubProtocol.requests(host: host).first)
        #expect(CloudStubProtocol.requests(host: host).count == 1)
        #expect(sent.request.url?.absoluteString == "https://\(host)/v1/messages")
        #expect(sent.request.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test")
        #expect(sent.request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        let body = try CloudStubProtocol.json(sent.body)
        #expect(body["model"] as? String == "claude-opus-5-5")
        #expect(body["max_tokens"] as? Int == 16_000)
        #expect(body["stream"] as? Bool == true)
        let content = try #require(((body["messages"] as? [[String: Any]])?.first)?["content"] as? [[String: Any]])
        #expect(content.count == 1)
        #expect(content[0]["type"] as? String == "text")
        let prompt = try #require(content[0]["text"] as? String)
        #expect(prompt.contains("into Chinese, Simplified (zh-Hans)."))
        #expect(prompt.hasSuffix(#"[{"i":0,"text":"Open Settings"},{"i":4,"text":"Free"}]"#))
    }

    @Test func chatCompletionRequestsCarryABearerKeyAndThePromptAsPlainText() async throws {
        let host = "translate-chat.test"
        let secrets = InMemorySecretStore()
        let resources = ActiveResources()
        let model = CloudModel(kind: .openAICompatible, name: "DeepSeek", address: "https://\(host)/v1", model: "deepseek-chat")
        try CloudStubProtocol.keyed(model, "sk-test", in: secrets)
        CloudStubProtocol.install(host: host, .init(status: 200, body: Self.chatStream(#"[{"i":1,"text":"Abrir"}]"#)))

        let translations = try await CloudStubProtocol.reader(secrets, resources).translate([1: "打开"], into: "es", with: model)
        #expect(translations == [1: "Abrir"])
        let sent = try #require(CloudStubProtocol.requests(host: host).first)
        #expect(sent.request.url?.absoluteString == "https://\(host)/v1/chat/completions")
        #expect(sent.request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        let body = try CloudStubProtocol.json(sent.body)
        #expect(body["model"] as? String == "deepseek-chat")
        #expect(body["stream"] as? Bool == true)
        let message = try #require((body["messages"] as? [[String: Any]])?.first)
        #expect((message["content"] as? String)?.contains("into Spanish (es).") == true)
        #expect(resources.isIdle)
    }

    @Test func aModelIsToldTheLanguageTheTextsAreInOnlyWhenThePersonSaid() async throws {
        let host = "translate-chat-source.test"
        let secrets = InMemorySecretStore()
        let model = CloudModel(kind: .openAICompatible, name: "DeepSeek", address: "https://\(host)/v1", model: "deepseek-chat")
        try CloudStubProtocol.keyed(model, "sk-test", in: secrets)
        CloudStubProtocol.install(host: host, .init(status: 200, body: Self.chatStream(#"[{"i":0,"text":"Pan"}]"#)))
        let reader = CloudStubProtocol.reader(secrets, ActiveResources())
        _ = try await reader.translate([0: "Pain"], from: "fr", into: "es", with: model)
        _ = try await reader.translate([0: "Pain"], into: "es", with: model)
        let prompts = try CloudStubProtocol.requests(host: host).map { sent in
            try #require(((try CloudStubProtocol.json(sent.body))["messages"] as? [[String: Any]])?.first?["content"] as? String)
        }
        try #require(prompts.count == 2)
        #expect(prompts[0].hasPrefix("Translate each text in the JSON array below from French (fr) into Spanish (es)."))
        #expect(prompts[1].hasPrefix("Translate each text in the JSON array below into Spanish (es)."))
    }

    @Test func aLongListGoesInSeveralRequestsAndComesBackWhole() async throws {
        let host = "translate-long.test"
        let secrets = InMemorySecretStore()
        let resources = ActiveResources()
        let model = CloudModel(kind: .openAICompatible, name: "L", address: "https://\(host)/v1", model: "m")
        try CloudStubProtocol.keyed(model, "k", in: secrets)
        let texts = Dictionary(uniqueKeysWithValues: (0..<95).map { ($0, "Label \($0)") })
        // Each request is answered with every translation; each takes the ones it asked for.
        let all = CloudStubProtocol.encoded(texts.keys.sorted().map { ["i": $0, "text": "标签 \($0)"] })
        CloudStubProtocol.install(host: host, .init(status: 200, body: Self.chatStream(all)))

        let translations = try await CloudStubProtocol.reader(secrets, resources).translate(texts, into: "zh-Hans", with: model)
        #expect(translations.count == 95)
        #expect(translations[94] == "标签 94")
        #expect(CloudStubProtocol.requests(host: host).count == 3)
        #expect(resources.isIdle)
    }

    @Test func errorsAMissingKeyARefusalAndNoTranslationAreSaid() async throws {
        let host = "translate-errors.test"
        let secrets = InMemorySecretStore()
        let resources = ActiveResources()
        let reader = CloudStubProtocol.reader(secrets, resources)
        let model = CloudModel(kind: .anthropic, name: "E", address: "https://\(host)", model: "claude-opus-5-5")
        CloudStubProtocol.install(host: host, .init(status: 429, body: #"{"error":{"message":"Slow down"}}"#))
        await #expect(throws: CloudReadingError.keyMissing) { try await reader.translate([0: "Open"], into: "ja", with: model) }
        #expect(CloudStubProtocol.requests(host: host).isEmpty)

        try CloudStubProtocol.keyed(model, "k", in: secrets)
        await #expect(throws: CloudReadingError.rateLimited("Slow down")) { try await reader.translate([0: "Open"], into: "ja", with: model) }

        let refusal = """
        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"refusal","stop_details":{"type":"refusal","explanation":"Declined."}}}

        event: message_stop
        data: {"type":"message_stop"}

        """
        CloudStubProtocol.install(host: host, .init(status: 200, body: refusal))
        await #expect(throws: CloudReadingError.translationRefused("Declined.")) { try await reader.translate([0: "Open"], into: "ja", with: model) }

        CloudStubProtocol.install(host: host, .init(status: 200, body: CloudStubProtocol.messagesStream("I’d be glad to help! Which language?")))
        await #expect(throws: CloudReadingError.noTranslation) { try await reader.translate([0: "Open"], into: "ja", with: model) }
        #expect(resources.isIdle)

        // Nothing to translate sends nothing.
        CloudStubProtocol.install(host: host, .init(status: 200, body: ""))
        #expect(try await reader.translate([0: " ", 1: "\n"], into: "ja", with: model).isEmpty)
        #expect(CloudStubProtocol.requests(host: host).isEmpty)
    }

    @Test func cancellingStopsTheTranslation() async throws {
        let host = "translate-silent.test"
        let secrets = InMemorySecretStore()
        let resources = ActiveResources()
        let model = CloudModel(kind: .openAICompatible, name: "S", address: "https://\(host)/v1", model: "m")
        try CloudStubProtocol.keyed(model, "k", in: secrets)
        CloudStubProtocol.install(host: host, .init(status: 0, body: ""))
        let reader = CloudStubProtocol.reader(secrets, resources)
        let texts = Dictionary(uniqueKeysWithValues: (0..<200).map { ($0, "Label \($0)") })
        let task = Task { try await reader.translate(texts, into: "fr", with: model) }
        try await Task.sleep(for: .milliseconds(300))
        // Five requests, three of them out at once.
        #expect(resources.snapshot[.cloudReading] == CloudTranslation.concurrentRequests)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(resources.isIdle)
    }
}
