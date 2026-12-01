import Foundation

/// The slice of Antigravity's `PredictionService.BidiGenerateContent` that dictation speaks,
/// hand-encoded: field numbers match the server's descriptors, so no protobuf library is needed.
enum AicodeWire {
    static let path = "/google.gca.aicode.v1alpha.PredictionService/BidiGenerateContent"
    static let host = "aicode.googleapis.com"
    /// The dictation model Antigravity selects server-side; a codename, not a public Gemini id.
    static let model = "models/proactive-observer-v10"
    static let sampleRate = 16_000
    /// Five minutes, which bounds the audio held in memory for one dictation.
    static let maximumSamples = sampleRate * 60 * 5

    enum ServerEvent: Equatable {
        case setupComplete
        /// The whole utterance so far, revised as speech continues.
        case interim(String)
        /// A settled piece of the transcript; pieces append.
        case transcript(String)
        case generationComplete
        case turnComplete
    }

    // MARK: - Client messages

    /// The server's own end-of-speech detection would cut a held dictation at any pause,
    /// so it is off: the key hold is the turn, opened and closed explicitly.
    static var setup: Data {
        let config = field(6, fieldVarint(1, 1))
        let transcription = field(2, [])
        let body = field(1, Array(model.utf8)) + field(5, config) + field(8, transcription)
        return frame(field(1, body))
    }

    static var activityStart: Data { frame(field(3, field(5, []))) }
    static var activityEnd: Data { frame(field(3, field(6, []))) }

    static func audio(_ pcm: Data) -> Data {
        let blob = field(1, Array("audio/pcm;rate=\(sampleRate)".utf8)) + field(2, Array(pcm))
        return frame(field(3, field(1, blob)))
    }

    /// Mono Float32 in [-1, 1] to the little-endian 16-bit PCM the server is told it gets.
    static func pcm(_ samples: ArraySlice<Float>) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            let value = Int16(max(-1, min(1, sample)) * Float(Int16.max)).littleEndian
            withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
        }
        return data
    }

    // MARK: - Server messages

    /// Splits gRPC length-prefixed frames off the front of `buffer`, leaving any partial tail.
    static func takeMessages(from buffer: inout Data) -> [Data] {
        var messages: [Data] = []
        while buffer.count >= 5 {
            let start = buffer.startIndex
            let length =
                Int(buffer[start + 1]) << 24 | Int(buffer[start + 2]) << 16
                | Int(buffer[start + 3]) << 8 | Int(buffer[start + 4])
            guard buffer.count >= 5 + length else { break }
            messages.append(Data(buffer[(start + 5)..<(start + 5 + length)]))
            buffer.removeSubrange(start..<(start + 5 + length))
        }
        return messages
    }

    static func events(in message: Data) -> [ServerEvent] {
        var events: [ServerEvent] = []
        for (number, value) in fields(message) {
            switch (number, value) {
            case (1, .bytes): events.append(.setupComplete)
            case (2, .bytes(let content)): events += contentEvents(content)
            default: break
            }
        }
        return events
    }

    private static func contentEvents(_ content: Data) -> [ServerEvent] {
        var events: [ServerEvent] = []
        for (number, value) in fields(content) {
            switch (number, value) {
            case (2, .varint(let flag)) where flag != 0: events.append(.generationComplete)
            case (3, .varint(let flag)) where flag != 0: events.append(.turnComplete)
            case (6, .bytes(let transcription)): events.append(.transcript(text(of: transcription)))
            case (11, .bytes(let transcription)): events.append(.interim(text(of: transcription)))
            default: break
            }
        }
        return events
    }

    private static func text(of transcription: Data) -> String {
        for case (1, .bytes(let text)) in fields(transcription) {
            return String(bytes: text, encoding: .utf8) ?? ""
        }
        return ""
    }

    // MARK: - Protobuf

    enum Value: Equatable {
        case varint(UInt64)
        case bytes(Data)
    }

    /// Unknown wire types end the walk: a malformed message yields what parsed before it.
    static func fields(_ data: Data) -> [(Int, Value)] {
        var result: [(Int, Value)] = []
        var index = data.startIndex
        func readVarint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while index < data.endIndex, shift < 64 {
                let byte = data[index]
                index += 1
                value |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }
        while index < data.endIndex, let key = readVarint() {
            let number = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let value = readVarint() else { return result }
                result.append((number, .varint(value)))
            case 2:
                guard let length = readVarint(), data.endIndex - index >= Int(length) else {
                    return result
                }
                result.append((number, .bytes(Data(data[index..<(index + Int(length))]))))
                index += Int(length)
            case 1:
                guard data.endIndex - index >= 8 else { return result }
                index += 8
            case 5:
                guard data.endIndex - index >= 4 else { return result }
                index += 4
            default:
                return result
            }
        }
        return result
    }

    static func varint(_ value: UInt64) -> [UInt8] {
        var value = value
        var bytes: [UInt8] = []
        while value >= 0x80 {
            bytes.append(UInt8(value & 0x7f) | 0x80)
            value >>= 7
        }
        bytes.append(UInt8(value))
        return bytes
    }

    static func field(_ number: UInt64, _ bytes: [UInt8]) -> [UInt8] {
        varint(number << 3 | 2) + varint(UInt64(bytes.count)) + bytes
    }

    static func fieldVarint(_ number: UInt64, _ value: UInt64) -> [UInt8] {
        varint(number << 3) + varint(value)
    }

    static func frame(_ message: [UInt8]) -> Data {
        let length = UInt32(message.count)
        return Data([0, UInt8(length >> 24), UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff),
            UInt8(length & 0xff)]) + Data(message)
    }
}
