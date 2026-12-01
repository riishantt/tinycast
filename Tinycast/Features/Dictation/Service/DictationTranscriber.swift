import Foundation
import Synchronization

/// Dictation's engine: Antigravity's cloud transcription, streamed while the user speaks.
@MainActor
final class DictationTranscriber {
    let auth = AntigravityAuth()

    func open() -> DictationStream { DictationStream(auth: auth) }

    /// A whole recording at once, which is how ⌃⌘R sends the last one again.
    func transcribe(_ samples: [Float]) async throws -> String {
        let stream = open()
        stream.send(samples[...])
        return try await stream.finish()
    }
}

/// One utterance. Audio sent before the connection is up waits, so the first words are kept.
@MainActor
final class DictationStream {
    private let auth: AntigravityAuth
    private var connection: AicodeConnection?
    private var opening: Task<Void, Never>?
    private var failure: DictationFailure?
    /// Every frame sent, so a stale token or a dropped network can be retried with the same audio.
    private var frames: [Data] = []
    private var isCancelled = false

    init(auth: AntigravityAuth) {
        self.auth = auth
        opening = Task { [weak self] in await self?.connect(force: false) }
    }

    private func connect(force: Bool) async {
        do {
            let token = try await auth.token(force: force)
            guard !isCancelled else { return }
            let connection = AicodeConnection(token: token)
            for frame in frames { connection.write(frame) }
            self.connection = connection
        } catch {
            failure = error
        }
    }

    func send(_ samples: ArraySlice<Float>) {
        guard !samples.isEmpty, !isCancelled else { return }
        let frame = AicodeWire.audio(AicodeWire.pcm(samples))
        frames.append(frame)
        connection?.write(frame)
    }

    func finish() async throws(DictationFailure) -> String {
        await opening?.value
        if let failure { throw failure }
        guard let connection else { throw .offline }
        switch await connection.finish() {
        case .success(let text): return text
        case .failure(let failure) where failure.isTransient && !isCancelled:
            connection.cancel()
            self.connection = nil
            await connect(force: failure == .signedOut)
            if let retryFailure = self.failure { throw retryFailure }
            guard let retry = self.connection else { throw failure }
            return try await retry.finish().get()
        case .failure(let failure):
            throw failure
        }
    }

    func cancel() {
        isCancelled = true
        opening?.cancel()
        connection?.cancel()
        connection = nil
        frames = []
    }
}

/// The HTTP/2 stream itself. URLSession carries a streamed body and its response at once,
/// which is all a bidirectional gRPC call needs, so there is no gRPC library.
final class AicodeConnection: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// Past this after the key is released, whatever has arrived is delivered.
    private static let finalTimeout = Duration.seconds(15)

    private struct State {
        var buffer = Data()
        var transcript = ""
        var interim = ""
        var committed = false
        var result: Result<String, DictationFailure>?
        var waiter: CheckedContinuation<Result<String, DictationFailure>, Never>?
    }

    private let state = Mutex(State())
    private let input: InputStream
    private let output: Pipe
    /// Writes block while the pipe is full, so they never run on the caller's thread.
    private let writes = DispatchQueue(label: "Tinycast.AicodeConnection.writes")
    private var session: URLSession?

    init(token: String) {
        var reader: InputStream?
        var writer: OutputStream?
        Stream.getBoundStreams(withBufferSize: 1 << 16, inputStream: &reader, outputStream: &writer)
        input = reader!
        output = Pipe(stream: writer!)
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        self.session = session
        var request = URLRequest(url: URL(string: "https://\(AicodeWire.host)\(AicodeWire.path)")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue("application/grpc", forHTTPHeaderField: "Content-Type")
        request.setValue("trailers", forHTTPHeaderField: "TE")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let output = self.output
        writes.async { output.stream.open() }
        write(AicodeWire.setup)
        write(AicodeWire.activityStart)
        session.uploadTask(withStreamedRequest: request).resume()
    }

    func write(_ data: Data) {
        let output = output
        writes.async {
            data.withUnsafeBytes { raw in
                guard var base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                var remaining = data.count
                while remaining > 0 {
                    let written = output.stream.write(base, maxLength: remaining)
                    guard written > 0 else { return }
                    base += written
                    remaining -= written
                }
            }
        }
    }

    /// Closes the turn and waits for the transcript, or for whatever arrived by the timeout.
    func finish() async -> Result<String, DictationFailure> {
        if let early = state.withLock({ state -> Result<String, DictationFailure>? in
            state.committed = true
            return state.result
        }) {
            return early
        }
        write(AicodeWire.activityEnd)
        let output = output
        writes.async { output.stream.close() }
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: Self.finalTimeout)
            guard !Task.isCancelled, let self else { return }
            resolve(fallback: .timedOut)
            cancel()
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { continuation in
            let ready = state.withLock { state -> Result<String, DictationFailure>? in
                if let result = state.result { return result }
                state.waiter = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }

    func cancel() {
        resolve(fallback: .other(""))
        session?.invalidateAndCancel()
        session = nil
        let output = output
        writes.async { output.stream.close() }
    }

    /// Touched only on `writes`, which is what makes handing it across threads safe.
    private struct Pipe: @unchecked Sendable {
        let stream: OutputStream
    }

    /// Text that already arrived outranks the failure: a dropped stream still pastes it.
    private func resolve(fallback failure: DictationFailure?) {
        resolve { state in
            let text = state.transcript.isEmpty ? state.interim : state.transcript
            guard text.isEmpty, let failure else { return .success(text) }
            return .failure(failure)
        }
    }

    private func resolve(_ result: Result<String, DictationFailure>) {
        resolve { _ in result }
    }

    private func resolve(_ make: (State) -> Result<String, DictationFailure>) {
        let settled = state.withLock { state -> Settled? in
            guard state.result == nil else { return nil }
            let result = make(state)
            state.result = result
            defer { state.waiter = nil }
            return Settled(result: result, waiter: state.waiter)
        }
        if let settled { settled.waiter?.resume(returning: settled.result) }
    }

    private struct Settled {
        let result: Result<String, DictationFailure>
        let waiter: CheckedContinuation<Result<String, DictationFailure>, Never>?
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        needNewBodyStream completionHandler: @escaping @Sendable (InputStream?) -> Void
    ) {
        completionHandler(input)
    }

    /// A call refused outright answers in its headers alone, so the status is readable here.
    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let http = response as? HTTPURLResponse
        if let status = (http?.value(forHTTPHeaderField: "grpc-status")).flatMap(Int.init), status != 0 {
            let detail = http?.value(forHTTPHeaderField: "grpc-message")?.removingPercentEncoding ?? ""
            resolve(.failure(.from(grpcStatus: status, detail: detail)))
        } else if let code = http?.statusCode, code != 200 {
            resolve(.failure(code == 401 ? .signedOut : .other("HTTP \(code)")))
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let done = state.withLock { state -> Bool in
            state.buffer.append(data)
            var done = false
            for message in AicodeWire.takeMessages(from: &state.buffer) {
                for event in AicodeWire.events(in: message) {
                    switch event {
                    case .interim(let text): state.interim = text
                    case .transcript(let piece): state.transcript += piece
                    // Before the key is up this is the server guessing at a pause; it is ignored.
                    case .generationComplete, .turnComplete: done = done || state.committed
                    case .setupComplete: break
                    }
                }
            }
            return done
        }
        if done { resolve(fallback: nil) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        resolve(fallback: error == nil ? nil : .offline)
        session.finishTasksAndInvalidate()
    }
}
