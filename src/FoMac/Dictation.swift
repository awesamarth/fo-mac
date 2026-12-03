import AppKit
@preconcurrency import AVFoundation
import CoreAudio
import FoCore
import Observation
import os
import SwiftUI

/// Speech-to-text into the composer, separate from live voice (as on Fo web and Android).
///
/// Android's flow: mint a short-lived token from Wajo (`/v1/voice:mintDictationToken`), then stream 16 kHz mono
/// PCM to Deepgram nova-3 over a WebSocket (`Sec-WebSocket-Protocol: bearer, <token>`). Interim results show
/// as you speak; on stop it sends `Finalize`, waits for the last words, then `CloseStream`.
@MainActor
@Observable
final class Dictation {
    enum Phase: Equatable { case idle, connecting, recording, finishing }

    private(set) var phase: Phase = .idle
    private(set) var level: Float = 0
    var error: String?

    private var stream: DictationStream?
    private var store: ChatStore?
    private var prefix = ""
    private var committed = ""
    private var interim = ""
    private var finalized = false
    private var attempt = UUID()

    var active: Bool { phase != .idle }

    func toggle(store: ChatStore, account: AccountStore?) {
        if active { stop() } else { start(store: store, account: account) }
    }

    func start(store: ChatStore, account: AccountStore?) {
        guard phase == .idle, let account else { return }
        let ticket = UUID()
        attempt = ticket
        error = nil
        phase = .connecting
        self.store = store
        let text = store.draft.text
        prefix = text.isEmpty || text.last?.isWhitespace == true ? text : text + " "
        committed = ""
        interim = ""
        Task {
            guard await Self.microphoneAllowed() else {
                return fail("Fo needs the microphone. Allow it in System Settings › Privacy & Security › Microphone.", ticket)
            }
            do {
                let token = try await account.mintDictationToken()
                guard attempt == ticket else { return }
                let language = account.dictationLanguage.isEmpty ? "multi" : account.dictationLanguage
                let stream = try DictationStream(token: token, language: language,
                                                 deviceUID: Microphones.shared.resolved?.uid) { [weak self] event in
                    Task { @MainActor in self?.handle(event, ticket: ticket) }
                }
                self.stream = stream
                try stream.start()
                phase = .recording
            } catch {
                fail((error as? LocalizedError)?.errorDescription ?? "Couldn’t start dictation. Try again.", ticket)
            }
        }
    }

    /// Stops listening, waits briefly for the last words, and leaves the text in the composer.
    func stop() {
        guard phase == .recording || phase == .connecting else { return }
        let ticket = attempt
        guard let stream else { return cancel() }
        phase = .finishing
        stream.stopAudio()
        finalized = false
        stream.sendFinalize()
        Task {
            // Wait for Deepgram's last words, at most 3 seconds.
            let deadline = ContinuousClock.now + .seconds(3)
            while !finalized, attempt == ticket, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard attempt == ticket else { return }
            stream.close()
            self.stream = nil
            level = 0
            phase = .idle
        }
    }

    /// Drops the session without waiting (switching chats, leaving the page).
    func cancel() {
        attempt = UUID()
        stream?.close()
        stream = nil
        level = 0
        phase = .idle
    }

    private func handle(_ event: DictationStream.Event, ticket: UUID) {
        guard attempt == ticket else { return }
        switch event {
        case .level(let value):
            level = phase == .recording ? value : 0
        case .result(let transcript, let isFinal, let fromFinalize):
            if isFinal {
                if !transcript.isEmpty { committed += (committed.isEmpty ? "" : " ") + transcript }
                interim = ""
            } else {
                interim = transcript
            }
            write()
            if fromFinalize { finalized = true }
        case .closed(let message):
            if let message, phase == .recording || phase == .connecting { fail(message, ticket) }
            else { finalized = true }
        }
    }

    private func write() {
        guard let store else { return }
        let spoken = [committed, interim].filter { !$0.isEmpty }.joined(separator: " ")
        var draft = store.draft
        draft.text = prefix + spoken
        store.draft = draft
    }

    private func fail(_ message: String, _ ticket: UUID) {
        guard attempt == ticket else { return }
        cancel()
        error = message
    }

    private static func microphoneAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }
}

/// Microphone capture and the Deepgram socket. Audio arrives on a capture queue, so this isn't main-actor bound.
///
/// Capture uses `AVCaptureSession` on the exact device Fo picked, delivering 16 kHz mono 16-bit PCM directly.
/// It never touches the output device, so headphones keep playing normally.
final class DictationStream: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum Event: Sendable {
        case level(Float)
        case result(String, isFinal: Bool, fromFinalize: Bool)
        case closed(String?)
    }

    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "io.github.awesamarth.fo.dictation.audio")
    private let socket: URLSessionWebSocketTask
    private let onEvent: @Sendable (Event) -> Void
    private let deviceUID: String?
    private let lock = NSLock()
    private var sending = true
    private var closed = false
    private var sentBytes = 0
    private static let log = Logger(subsystem: "io.github.awesamarth.fo", category: "dictation")

    init(token: String, language: String, deviceUID: String?, onEvent: @escaping @Sendable (Event) -> Void) throws {
        self.onEvent = onEvent
        self.deviceUID = deviceUID
        var url = URLComponents(string: "wss://api.deepgram.com/v1/listen")!
        url.queryItems = [("model", "nova-3"), ("encoding", "linear16"), ("sample_rate", "16000"), ("channels", "1"),
                          ("interim_results", "true"), ("smart_format", "true"), ("endpointing", "1200"),
                          ("utterance_end_ms", "1500"), ("language", language)].map { URLQueryItem(name: $0.0, value: $0.1) }
        socket = URLSession.shared.webSocketTask(with: url.url!, protocols: ["bearer", token])
        super.init()
    }

    func start() throws {
        guard let device = deviceUID.flatMap(AVCaptureDevice.init(uniqueID:)) ?? AVCaptureDevice.default(for: .audio) else {
            throw DictationFailure("No microphone is available.")
        }
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw DictationFailure("Couldn’t use \(device.localizedName).")
        }
        session.addInput(input)
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        output.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(output)
        session.commitConfiguration()
        Self.log.info("capturing from \(device.localizedName, privacy: .public)")
        socket.resume()
        receive()
        session.startRunning()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock(); let live = sending; lock.unlock()
        guard live, let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return }
        var bytes = Data(count: length)
        let status = bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
        guard status == kCMBlockBufferNoErr else { return }
        // Loudness for the composer's waveform.
        let rms: Float = bytes.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            guard !samples.isEmpty else { return 0 }
            var sum: Float = 0
            for sample in samples { let value = Float(sample) / 32_768; sum += value * value }
            return (sum / Float(samples.count)).squareRoot()
        }
        onEvent(.level(min(1, rms * 8)))
        lock.lock(); sentBytes += length; let total = sentBytes; lock.unlock()
        if total / 32_000 != (total - length) / 32_000 { Self.log.info("sent \(total) bytes of audio") }
        socket.send(.data(bytes)) { error in if let error { Self.log.error("send failed: \(error.localizedDescription)") } }
    }

    func stopAudio() {
        lock.lock(); sending = false; lock.unlock()
        if session.isRunning { session.stopRunning() }
    }

    func sendFinalize() { socket.send(.string(#"{"type":"Finalize"}"#)) { _ in } }

    func close() {
        lock.lock(); let wasClosed = closed; closed = true; lock.unlock()
        guard !wasClosed else { return }
        stopAudio()
        socket.send(.string(#"{"type":"CloseStream"}"#)) { [socket] _ in socket.cancel(with: .normalClosure, reason: nil) }
    }

    private func receive() {
        socket.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                if case .string(let text) = message {
                    let type = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])?["type"] as? String
                    Self.log.info("received \(type ?? "?", privacy: .public) (\(text.count) chars)")
                    self.parse(text)
                }
                self.receive()
            case .failure(let error):
                Self.log.error("socket closed: \(error.localizedDescription, privacy: .public) code \(self.socket.closeCode.rawValue)")
                self.lock.lock(); let expected = self.closed; self.lock.unlock()
                self.onEvent(.closed(expected ? nil : "Dictation lost its connection. Try again."))
            }
        }
    }

    private func parse(_ text: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              object["type"] as? String == "Results",
              let channel = object["channel"] as? [String: Any],
              let alternatives = channel["alternatives"] as? [[String: Any]] else { return }
        let transcript = (alternatives.first?["transcript"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        onEvent(.result(transcript, isFinal: object["is_final"] as? Bool ?? false,
                        fromFinalize: object["from_finalize"] as? Bool ?? false))
    }
}

struct DictationFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Fo web's dictation waveform: a few bars that follow your voice while recording.
struct DictationWaveform: View {
    let level: Float
    @State private var history: [CGFloat] = Array(repeating: 0, count: 14)

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(history.indices, id: \.self) { index in
                Capsule().fill(FoColors.text.opacity(0.75))
                    .frame(width: 2.5, height: 4 + history[index] * 18)
            }
        }
        .frame(height: 40)
        .animation(.easeOut(duration: 0.08), value: history)
        .onChange(of: level) { _, value in
            history.removeFirst()
            history.append(CGFloat(value))
        }
        .accessibilityHidden(true)
    }
}
