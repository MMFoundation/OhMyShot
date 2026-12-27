import Foundation
import Testing
@testable import OMSCore

/// Translating with Lara Translate (LaraTranslation.swift): its access key as the Keychain keeps it, the signed request
/// that trades the key for a token, and the translations read back from Lara's answer.
struct LaraTranslationTests {
    @Test func theAccessKeyIsKeptAsOneItemWithBothItsParts() {
        let key = LaraAccessKey(id: " AK-TEST\n", secret: " lara-secret ")
        #expect(key.id == "AK-TEST" && key.secret == "lara-secret")
        #expect(key.stored == #"{"id":"AK-TEST","secret":"lara-secret"}"#)
        #expect(LaraAccessKey(stored: key.stored) == key)
        // A key kept for another service, or one missing a part, isn't Lara's.
        #expect(LaraAccessKey(stored: "sk-test") == nil)
        #expect(LaraAccessKey(stored: #"{"id":"AK-TEST","secret":""}"#) == nil)
    }

    @Test func theKeyIsTradedForATokenInARequestSignedAsLarasLibrariesSignIt() throws {
        let url = try #require(URL(string: "https://api.laratranslate.com/v2/auth"))
        let key = LaraAccessKey(id: "AK-TEST", secret: "lara-secret")
        let request = try CloudReader.laraAuthRequest(to: url, key: key, date: Date(timeIntervalSince1970: 1_796_986_717))
        #expect(request.httpMethod == "POST")
        #expect(request.httpBody == Data(#"{"id":"AK-TEST"}"#.utf8))
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Content-MD5") == "AA93ucaKZZh2idg+LwQ7Xg==")
        #expect(request.value(forHTTPHeaderField: "X-Lara-Date") == "Fri, 11 Dec 2026 10:58:37 GMT")
        // The HMAC-SHA256, with the secret, of "POST", the path, the body's MD5, its type, and the date, a line each,
        // as Lara's Python library computes it.
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Lara:VWBMtmW8JxT/0gTAsvKgR96IeyTuSgqvSwXZIqVlQJ0=")
    }

    @Test func aTranslationTradesTheKeyOnceAndSendsTheTextsWithTheToken() async throws {
        let host = "lara-translate.test"
        let model = Self.lara(at: host)
        let secrets = InMemorySecretStore()
        try CloudStubProtocol.keyed(model, LaraAccessKey(id: "AK-TEST", secret: "lara-secret").stored, in: secrets)
        let resources = ActiveResources()
        // One answer serves both requests: its token the key's, its translations the texts'.
        CloudStubProtocol.install(host: host, .init(status: 200, body: #"{"token":"jwt-test","translation":["Hola","Adiós"]}"#))
        let result = try await CloudStubProtocol.reader(secrets, resources).translate([3: "Goodbye", 0: "Hello"], into: "es", with: model)
        #expect(result == [0: "Hola", 3: "Adiós"])
        #expect(resources.isIdle)

        let sent = CloudStubProtocol.requests(host: host)
        try #require(sent.count == 2)
        #expect(sent[0].request.url?.absoluteString == "https://\(host)/v2/auth")
        #expect(sent[0].request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Lara:") == true)
        #expect(try CloudStubProtocol.json(sent[0].body)["id"] as? String == "AK-TEST")
        #expect(sent[1].request.url?.absoluteString == "https://\(host)/v2/translate")
        #expect(sent[1].request.value(forHTTPHeaderField: "Authorization") == "Bearer jwt-test")
        #expect(sent[1].request.value(forHTTPHeaderField: "X-No-Trace") == "true")
        let body = try CloudStubProtocol.json(sent[1].body)
        #expect(body["q"] as? [String] == ["Hello", "Goodbye"])
        #expect(body["target"] as? String == "es")
        #expect(body["content_type"] as? String == "text/plain")
        #expect(body["source"] == nil)
        // The secret signs; it is never sent.
        for (request, body) in sent {
            #expect(!String(decoding: body, as: UTF8.self).contains("lara-secret"))
            #expect(!(request.allHTTPHeaderFields ?? [:]).values.contains { $0.contains("lara-secret") })
        }
    }

    @Test func aKeyIsCheckedByTradingItForATokenAlone() async throws {
        let host = "lara-check.test"
        let model = Self.lara(at: host)
        let secrets = InMemorySecretStore()
        try CloudStubProtocol.keyed(model, LaraAccessKey(id: "AK-TEST", secret: "lara-secret").stored, in: secrets)
        CloudStubProtocol.install(host: host, .init(status: 200, body: #"{"token":"jwt-test"}"#))
        try await CloudStubProtocol.reader(secrets, ActiveResources()).checkLaraKey(with: model)
        #expect(CloudStubProtocol.requests(host: host).map { $0.request.url?.path } == ["/v2/auth"])

        // An answer without a token fails the check.
        CloudStubProtocol.install(host: host, .init(status: 200, body: "{}"))
        await #expect(throws: CloudReadingError.unexpectedAnswer) {
            try await CloudStubProtocol.reader(secrets, ActiveResources()).checkLaraKey(with: model)
        }
    }

    @Test func aKeyLaraRefusesNoKeyAndAPaymentDueAreSaid() async throws {
        let host = "lara-errors.test"
        let model = Self.lara(at: host)
        let secrets = InMemorySecretStore()
        await #expect(throws: CloudReadingError.keyMissing) {
            try await CloudStubProtocol.reader(secrets, ActiveResources()).translate([0: "Hello"], into: "fr", with: model)
        }
        // A key kept that isn't an ID and a secret is as good as none; nothing is sent.
        try CloudStubProtocol.keyed(model, "sk-test", in: secrets)
        CloudStubProtocol.install(host: host, .init(status: 200, body: #"{"token":"jwt-test"}"#))
        await #expect(throws: CloudReadingError.keyMissing) {
            try await CloudStubProtocol.reader(secrets, ActiveResources()).translate([0: "Hello"], into: "fr", with: model)
        }
        #expect(CloudStubProtocol.requests(host: host).isEmpty)

        try CloudStubProtocol.keyed(model, LaraAccessKey(id: "AK-TEST", secret: "wrong").stored, in: secrets)
        CloudStubProtocol.install(host: host, .init(status: 401, body: #"{"status":401,"error":{"type":"AuthenticationError","message":"Invalid credentials"}}"#))
        await #expect(throws: CloudReadingError.keyRejected("Invalid credentials")) {
            try await CloudStubProtocol.reader(secrets, ActiveResources()).translate([0: "Hello"], into: "fr", with: model)
        }
        CloudStubProtocol.install(host: host, .init(status: 402, body: #"{"status":402,"error":{"type":"PaymentRequired","message":"Quota exceeded"}}"#))
        await #expect(throws: CloudReadingError.rateLimited("Quota exceeded")) {
            try await CloudStubProtocol.reader(secrets, ActiveResources()).translate([0: "Hello"], into: "fr", with: model)
        }
    }

    @Test func theTranslationsAreTheLastLineOfLarasAnswer() throws {
        let streamed = """
        {"status":200,"data":{"translation":["Ho"]}}
        {"status":200,"data":{"translation":["Hola","Adiós"],"source_language":"en-US"}}

        """
        #expect(try CloudReader.laraTranslations(in: Data(streamed.utf8)) == ["Hola", "Adiós"])
        #expect(try CloudReader.laraTranslations(in: Data(#"{"status":200,"content":{"translation":"Hola"}}"#.utf8)) == ["Hola"])
        #expect(try CloudReader.laraTranslations(in: Data(#"{"translation":["Hola"]}"#.utf8)) == ["Hola"])
        // An error on its last line is Lara's, even with the answer's status a success.
        #expect(throws: CloudReadingError.keyRejected("Token expired")) {
            try CloudReader.laraTranslations(in: Data(#"{"status":401,"error":{"type":"AuthenticationError","message":"Token expired"}}"#.utf8))
        }
        #expect(throws: CloudReadingError.unexpectedAnswer) { try CloudReader.laraTranslations(in: Data()) }
        #expect(throws: CloudReadingError.unexpectedAnswer) { try CloudReader.laraTranslations(in: Data(#"{"status":200,"data":{}}"#.utf8)) }
    }

    @Test func aBrokenTerminalLineNeverReturnsAPartialTranslation() throws {
        let first = #"{"status":200,"data":{"translation":["Ho"]}}"# + "\r\n"
        let truncated = first + #"{"status":200,"data":{"translation":["Hola"]"# + "\n \t\n"
        #expect(throws: CloudReadingError.unexpectedAnswer) { try CloudReader.laraTranslations(in: Data(truncated.utf8)) }
        let finished = first + #"{"status":200,"data":{"translation":["Hola"]}}"# + "\r\n\t \r\n"
        #expect(try CloudReader.laraTranslations(in: Data(finished.utf8)) == ["Hola"])
        let denied = first + #"{"status":401,"error":{"message":"Expired"}}"# + "\n"
        #expect(throws: CloudReadingError.keyRejected("Expired")) { try CloudReader.laraTranslations(in: Data(denied.utf8)) }
        let formatted = "{\n  \"translation\": [\"Hola\"]\n}"
        #expect(try CloudReader.laraTranslations(in: Data(formatted.utf8)) == ["Hola"])
    }

    @Test func laraIsToldTheLanguageTheTextsAreInAsItNamesATarget() async throws {
        let host = "lara-source.test"
        let model = Self.lara(at: host)
        let secrets = InMemorySecretStore()
        try CloudStubProtocol.keyed(model, LaraAccessKey(id: "AK-TEST", secret: "lara-secret").stored, in: secrets)
        CloudStubProtocol.install(host: host, .init(status: 200, body: #"{"token":"jwt-test","translation":["Bread"]}"#))
        let reader = CloudStubProtocol.reader(secrets, ActiveResources())
        _ = try await reader.translate([0: "麵包"], from: "zh-Hant", into: "en", with: model)
        _ = try await reader.translate([0: "Pain"], from: "fr", into: "en", with: model)
        let bodies = try CloudStubProtocol.requests(host: host).filter { $0.request.url?.path == "/v2/translate" }.map { try CloudStubProtocol.json($0.body) }
        #expect(bodies.map { $0["source"] as? String } == ["zh-TW", "fr"])
        #expect(bodies.map { $0["target"] as? String } == ["en", "en"])
    }

    @Test func chineseIsAskedForByRegionAndTheRestAsStored() {
        #expect(CloudReader.laraLanguage("zh-Hans") == "zh-CN")
        #expect(CloudReader.laraLanguage("zh-Hant") == "zh-TW")
        #expect(CloudReader.laraLanguage("ja") == "ja")
        #expect(CloudReader.laraLanguage("pt-BR") == "pt-BR")
    }

    private static func lara(at host: String) -> CloudModel {
        var model = CloudModel.Preset.lara.makeModel()
        model.address = "https://\(host)"
        return model
    }
}
