import Foundation
import Testing

@testable import Tinycast

extension DictationSuite {
    @Suite("Transcription")
    struct DictationTests {
        // MARK: Formatting

        @Test func withoutContextOnlyTheSurroundingWhitespaceGoes() {
            #expect(DictationTextFormatter.format("  Hello. \n", context: nil) == "Hello.")
        }

        @Test(arguments: [
            ("hello", "", "", "Hello"), ("World", "Hello", "", " world"), ("world", "Hello.", "", " World"),
            ("hello", "Wait. ", "", "Hello"), ("hello", "Wait\n  ", "", "Hello"),
            ("World", "Hello ", "again", "world "), ("hello", "(", ")", "hello"),
            ("application", "l’", "", "application")
        ])
        func capitalizationAndSpacingFollowTheText(
            _ transcription: String, _ before: String, _ after: String, _ expected: String
        ) {
            let context = DictationTextFormatter.Context(before: before[...], after: after[...])
            #expect(DictationTextFormatter.format(transcription, context: context) == expected)
        }

        @Test(arguments: [
            ("Tinycast", "Use", "again", " Tinycast "), ("world", "Hello.", "", " world"),
            ("hello", "", "", "hello"), ("World.", "Hello ", ")", "World.")
        ])
        func withoutAdaptingCapitalizationOnlySpacingChanges(
            _ transcription: String, _ before: String, _ after: String, _ expected: String
        ) {
            let context = DictationTextFormatter.Context(before: before[...], after: after[...])
            let formatted = DictationTextFormatter.format(
                transcription, context: context, adaptCapitalization: false)
            #expect(formatted == expected)
        }

        @Test func contextCanBeSlicesOfALargerDocument() {
            let document = "prefix. Text to replace suffix"
            let context = DictationTextFormatter.Context(
                before: document.prefix(7), after: document.suffix(6))
            #expect(DictationTextFormatter.format("world", context: context) == " World ")
        }

        @Test(arguments: [
            (" world peace", "Hello world", " peace"), ("theatre tickets", "said the", "theatre tickets"),
            (" world", "Hello world", ""), ("good morning", "Hello world", "good morning"),
            (" hello", "", " hello"), ("Für, Jonathan", "kein kuchen für", " Jonathan"),
            ("ein Kuchen für Jonathan", "aber kein Kuchen für", " Jonathan"),
            ("äh also weiter gehts", "und dann", "äh also weiter gehts")
        ])
        func echoOfThePreviousWordsIsStripped(_ text: String, _ previous: String, _ expected: String) {
            #expect(DictationTextFormatter.stripEcho(text, after: previous) == expected)
        }

        // MARK: Wire

        static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

        /// Byte-for-byte what the server accepted in a recorded session.
        @Test func framesMatchARecordedSession() {
            #expect(Self.hex(AicodeWire.activityStart) == "00000000041a022a00")
            #expect(Self.hex(AicodeWire.activityEnd) == "00000000041a023200")
            #expect(
                Self.hex(AicodeWire.setup)
                    == "000000002b0a290a1d" + Self.hex(Data(AicodeWire.model.utf8)) + "2a0432020801"
                    + "42021200")
            #expect(Self.hex(AicodeWire.pcm([0, 1, -1])) == "0000ff7f0180", "PCM is little-endian Int16")
        }

        @Test func wholeFramesComeOutAndAPartialTailStays() {
            var buffer =
                Data([0, 0, 0, 0, 2, 0x0a, 0x00, 0, 0, 0, 0, 11])
                + Data([0x12, 0x09, 0x5a, 0x07, 0x0a, 0x05]) + Data("Hello".utf8) + Data([0, 0])
            let messages = AicodeWire.takeMessages(from: &buffer)
            #expect(messages.count == 2)
            #expect(buffer.count == 2)
            #expect(AicodeWire.events(in: messages[0]) == [.setupComplete])
            #expect(AicodeWire.events(in: messages[1]) == [.interim("Hello")])
        }

        @Test func serverEventsDecode() {
            let final = Data([0x12, 0x09, 0x32, 0x07, 0x0a, 0x05]) + Data("Done.".utf8)
            #expect(AicodeWire.events(in: final) == [.transcript("Done.")])
            #expect(AicodeWire.events(in: Data([0x12, 0x02, 0x10, 0x01])) == [.generationComplete])
            #expect(AicodeWire.events(in: Data([0x12, 0x05, 0x32])).isEmpty, "a truncated message")
        }

        // MARK: Failures

        @Test func grpcStatusesMapToFailures() {
            #expect(DictationFailure.from(grpcStatus: 16, detail: "") == .signedOut)
            #expect(DictationFailure.from(grpcStatus: 14, detail: "") == .offline)
            #expect(
                DictationFailure.from(grpcStatus: 8, detail: "Your quota will reset after 1m14s.")
                    == .quota(resetIn: 74))
            let business = "not available for business accounts"
            #expect(DictationFailure.from(grpcStatus: 7, detail: business) == .notEligible)
        }

        @Test func aQuotaCountdownReads() {
            #expect(DictationFailure.resetDelay("reset after 1h2m") == 3720)
            #expect(DictationFailure.resetDelay("no countdown") == nil)
        }

        @Test func onlyAStaleTokenIsRetried() {
            #expect(DictationFailure.signedOut.isTransient)
            #expect(!DictationFailure.quota(resetIn: nil).isTransient)
        }
    }
}
