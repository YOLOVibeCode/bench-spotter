import Foundation
import Testing
@testable import SpotterCore

@Suite("Settings")
struct SettingsTests {
    @Test("the defaults are the numbers in the README")
    func defaults() {
        let settings = SpotterSettings()
        #expect(settings.keyWord == "Okay Spotter")
        #expect(settings.keyWordSpellings.contains("hey spotter"))
        #expect(settings.followUpSeconds == 12)  // "For 12 seconds after an answer"
        #expect(settings.replySeconds == 120)  // "for two minutes"
        #expect(settings.maxPictureSide == 1280)  // "no more than 1,280 pixels on the long side"
        #expect(settings.hearing == .glasses)
        #expect(settings.pictureWay == .frame)
        #expect(!settings.photoOnRequest)  // "Off by default"
        #expect(settings.ownVoiceTailSeconds > 0)
        #expect(Hearing.allCases.map(\.rawValue) == ["glasses", "stream", "headset"])
        #expect(PictureWay.allCases.map(\.rawValue) == ["frame", "still"])
        #expect(Tone.allCases.map(\.rawValue) == ["listening", "heard", "working", "error", "connectionLost", "ended"])
    }

    @Test("settings survive being saved and read")
    func roundTrip() throws {
        var settings = SpotterSettings()
        settings.keyWord = "Computer"
        settings.keyWordSpellings = ["computer", "commuter"]
        settings.hearing = .headset
        settings.pictureWay = .still
        settings.photoOnRequest = true
        settings.replySeconds = 90
        settings.voice = "a-voice"
        let read = try JSONDecoder().decode(SpotterSettings.self, from: JSONEncoder().encode(settings))
        #expect(read == settings)
    }

    @Test("settings saved by an older build still load: what is missing keeps its default")
    func olderSettings() throws {
        let read = try JSONDecoder().decode(SpotterSettings.self, from: Data(#"{"hearing":"stream","followUpSeconds":20}"#.utf8))
        var expected = SpotterSettings()
        expected.hearing = .stream
        expected.followUpSeconds = 20
        #expect(read == expected)
        #expect(try JSONDecoder().decode(SpotterSettings.self, from: Data("{}".utf8)) == SpotterSettings())
    }

    @Test("every setting is saved")
    func everySettingIsSaved() throws {
        let saved = try #require(BrainJSON.object(try JSONEncoder().encode({
            var settings = SpotterSettings()
            settings.voice = "a-voice"
            return settings
        }())))
        #expect(saved.count == Mirror(reflecting: SpotterSettings()).children.count)
    }

    @Test("which hearing set-ups give sound")
    func audio() {
        #expect(!Hearing.glasses.hasAudio)
        #expect(Hearing.stream.hasAudio)
        #expect(Hearing.headset.hasAudio)
    }

    @Test("hints for a recogniser: the key word and the short commands")
    func vocabulary() {
        let words = SpotterSettings().recogniserVocabulary
        #expect(words.first == "Okay Spotter")
        #expect(words.contains("Spotter"))
        #expect(words.contains("next"))
        #expect(Set(words.map { $0.lowercased() }).count == words.count)
    }

    @Test("the brain's time limits come from the settings")
    func timeouts() {
        var settings = SpotterSettings()
        settings.brainSilenceSeconds = 7
        #expect(settings.brainTimeouts == BrainTimeouts(start: 60, silence: 7, answer: 180, quick: 5))
    }
}

@Suite("The pairing link")
struct PairingLinkTests {
    @Test("a link is read")
    func parse() throws {
        let link = try PairingLink("benchspotter://pair?url=http%3A%2F%2Fbrain.example.net%3A8787&token=abc-123_XYZ")
        #expect(link.url.absoluteString == "http://brain.example.net:8787")
        #expect(link.token == "abc-123_XYZ")
    }

    @Test("https, a path, and white space around a pasted link")
    func parseMore() throws {
        let link = try PairingLink("  benchspotter://pair?url=https%3A%2F%2Fbrain.example.net%2Fspotter&token=t%2B%2F%3D\n")
        #expect(link.url.absoluteString == "https://brain.example.net/spotter")
        #expect(link.token == "t+/=")
        // The address may also be pasted without percent signs.
        #expect(try PairingLink("benchspotter://pair?url=http://brain.example.net:8787&token=abc").url.host() == "brain.example.net")
        #expect(try PairingLink("BenchSpotter://PAIR?url=http://brain.example.net&token=abc").token == "abc")
    }

    @Test("a link is built, and reads back the same")
    func build() throws {
        let link = try PairingLink(url: URL(string: "http://brain.example.net:8787")!, token: "a b+c/d=e&f")
        #expect(link.link == "benchspotter://pair?url=http%3A%2F%2Fbrain.example.net%3A8787&token=a%20b%2Bc%2Fd%3De%26f")
        #expect(try PairingLink(link.link) == link)
    }

    @Test("what is refused", arguments: [
        ("https://example.net/pair?url=http://a&token=b", PairingLink.Problem.notAPairingLink),
        ("benchspotter://other?url=http://a&token=b", .notAPairingLink),
        ("not a link at all", .notAPairingLink),
        ("", .notAPairingLink),
        ("benchspotter://pair?token=abc", .missingAddress),
        ("benchspotter://pair?url=&token=abc", .missingAddress),
        ("benchspotter://pair?url=http://brain.example.net", .missingToken),
        ("benchspotter://pair?url=http://brain.example.net&token=", .missingToken),
        ("benchspotter://pair?url=ftp://brain.example.net&token=abc", .addressNotHTTP),
        ("benchspotter://pair?url=brain.example.net:8787&token=abc", .addressNotHTTP),
        ("benchspotter://pair?url=http%3A%2F%2F&token=abc", .addressHasNoHost),
        ("benchspotter://pair?url=http:///path&token=abc", .addressHasNoHost),
    ])
    func refused(_ text: String, _ problem: PairingLink.Problem) {
        #expect(throws: problem) { try PairingLink(text) }
    }

    @Test("an address must be http or https with a host, also when it is not pasted")
    func refusedParts() {
        #expect(throws: PairingLink.Problem.addressNotHTTP) { try PairingLink(url: URL(string: "file:///tmp/x")!, token: "t") }
        #expect(throws: PairingLink.Problem.missingToken) { try PairingLink(url: URL(string: "http://brain.example.net")!, token: "  ") }
    }

    @Test("the token is not printed")
    func tokenIsHidden() throws {
        let link = try PairingLink(url: URL(string: "http://brain.example.net")!, token: "very-secret-token")
        #expect(!"\(link)".contains("very-secret-token"))
        #expect(!String(reflecting: link).contains("very-secret-token"))
    }
}

@Suite("Sorting a failure into a tone and a sentence")
struct BrainProblemTests {
    @Test("the link", arguments: [
        (URLError.Code.cannotConnectToHost, BrainProblem.Kind.unreachable, Tone.connectionLost),
        (.notConnectedToInternet, .unreachable, .connectionLost),
        (.cannotFindHost, .unreachable, .connectionLost),
        (.timedOut, .timedOut, .connectionLost),
        (.networkConnectionLost, .cutOff, .connectionLost),
        (.appTransportSecurityRequiresSecureConnection, .other, .error),
    ])
    func link(_ code: URLError.Code, _ kind: BrainProblem.Kind, _ tone: Tone) throws {
        let problem = try #require(BrainProblem.classify(URLError(code)))
        #expect(problem.kind == kind)
        #expect(problem.tone == tone)
        #expect(!problem.say.isEmpty)
        #expect(problem.isConnection == (tone == .connectionLost))
    }

    @Test("a cancelled call is not a problem")
    func cancelled() {
        #expect(BrainProblem.classify(CancellationError()) == nil)
        #expect(BrainProblem.classify(URLError(.cancelled)) == nil)
    }

    @Test("a refused call: the brain's own sentence is used")
    func refusedCall() throws {
        let unauthorized = try #require(BrainProblem.classify(
            BrainTransportError.http(status: 401, code: "unauthorized", say: "The brain did not accept the token.")))
        #expect(unauthorized.kind == .refused)
        #expect(unauthorized.tone == .error)
        #expect(unauthorized.say == "The brain did not accept the token.")

        let notSignedIn = try #require(BrainProblem.classify(BrainTransportError.http(status: 503, code: "not_signed_in", say: nil)))
        #expect(notSignedIn.kind == .brain)
        #expect(notSignedIn.code == "not_signed_in")
        #expect(notSignedIn.say == "Claude Code on the Mac is not signed in.")

        let bare = try #require(BrainProblem.classify(BrainTransportError.http(status: 401, code: nil, say: nil)))
        #expect(bare.kind == .refused)
        #expect(bare.code == "http_401")
        let server = try #require(BrainProblem.classify(BrainTransportError.http(status: 500, code: nil, say: nil)))
        #expect(server.code == "http_500")
        #expect(server.tone == .error)
    }

    @Test("an answer that broke off is a lost connection")
    func cutOff() throws {
        let problem = try #require(BrainProblem.classify(BrainTransportError.endedEarly))
        #expect(problem.kind == .cutOff)
        #expect(problem.tone == .connectionLost)
    }

    @Test("something that is not the brain answered")
    func notTheBrain() throws {
        #expect(try #require(BrainProblem.classify(BrainTransportError.notEventStream(contentType: "text/html"))).tone == .error)
    }

    @Test("an error event: the error tone and the brain's sentence, or one of ours when it sent none", arguments: [
        "not_signed_in", "busy", "timeout", "brain_restarted", "bad_request", "something_new",
    ])
    func errorEvent(_ code: String) {
        let told = BrainProblem(event: BrainErrorEvent(code: code, say: "The brain says this."))
        #expect(told.tone == .error)
        #expect(told.say == "The brain says this.")
        #expect(told.code == code)
        #expect(!told.isConnection)
        let untold = BrainProblem(event: BrainErrorEvent(code: code))
        #expect(!untold.say.isEmpty)
    }

    @Test("any other error still gives a tone and a sentence")
    func anythingElse() throws {
        struct Odd: Error {}
        let problem = try #require(BrainProblem.classify(Odd()))
        #expect(problem.tone == .error)
        #expect(!problem.say.isEmpty)
    }
}
