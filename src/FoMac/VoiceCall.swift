import AVFoundation
import FoCore
import LiveKit
import Observation
import SwiftUI

/// One live voice conversation with Fo, as on Android: Wajo issues a LiveKit room, the Mac joins
/// with its microphone, Fo's agent speaks back, and captions arrive on `lk.transcription`.
@MainActor
@Observable
final class VoiceCall {
    enum Phase: Equatable { case idle, preparing, live, ending, failed(String) }

    private(set) var phase: Phase = .idle {
        didSet { CallStatus.shared.active = phase == .live || phase == .preparing }
    }
    /// The call keeps running while you use the rest of the app; a bar at the top of the window stands in for it.
    var minimized = false
    /// Fo is in the room. Fo's agent doesn't publish LiveKit's `lk.agent.state`, so this and `agentSpeaking` come from
    /// the room itself, as on Android: presence from the participant list, speaking from the loudness of Fo's audio.
    private(set) var agentJoined = false
    private(set) var agentSpeaking = false
    private var monitor: Task<Void, Never>?
    private var meter: AgentLevelMeter?
    private weak var meteredTrack: RemoteAudioTrack?
    private weak var store: ChatStore?
    private(set) var session: Session?
    private(set) var muted = false
    private(set) var sessionID: String?
    var captionsVisible: Bool = UserDefaults.standard.object(forKey: "voice.captionsVisible") as? Bool ?? true {
        didSet { UserDefaults.standard.set(captionsVisible, forKey: "voice.captionsVisible") }
    }
    private var attempt = UUID()

    var active: Bool { phase != .idle }

    func start(with store: ChatStore) {
        guard phase == .idle || { if case .failed = phase { true } else { false } }() else { return }
        let ticket = UUID()
        attempt = ticket
        phase = .preparing
        muted = false
        minimized = false
        agentJoined = false
        agentSpeaking = false
        self.store = store
        Task {
            guard await Self.microphoneAllowed() else {
                fail("Fo Mac needs the microphone. Allow it in System Settings › Privacy & Security › Microphone.", ticket)
                return
            }
            do {
                let room = try await store.startVoiceCall()
                guard attempt == ticket else { return }
                let session = Session(tokenSource: LiteralTokenSource(serverURL: room.serverURL, participantToken: room.token),
                                      options: SessionOptions(preConnectAudio: false, agentConnectTimeout: 25))
                self.session = session
                sessionID = room.sessionID
                await Self.prepareAudio()
                await session.start()
                guard attempt == ticket else { await session.end(); return }
                if let error = session.error {
                    fail(error.localizedDescription, ticket)
                    await session.end()
                } else {
                    phase = .live
                    startMonitor(session)
                }
            } catch {
                fail((error as? VoiceFailure)?.errorDescription ?? VoiceFailure.network.errorDescription!, ticket)
            }
        }
    }

    func toggleMute() {
        guard let session, phase == .live else { return }
        let target = !muted
        Task {
            do {
                _ = try await session.room.localParticipant.setMicrophone(enabled: !target)
                muted = target
            } catch {
                // Leave the control showing the real state.
            }
        }
    }

    /// Ends the call, then opens the conversation it produced (if Wajo saved it as a chat).
    func hangUp(store: ChatStore) {
        guard phase == .live || phase == .preparing else { dismiss(); return }
        attempt = UUID()
        phase = .ending
        stopMonitor()
        let session = self.session
        let sessionID = self.sessionID
        Task {
            await session?.end()
            Self.restoreAudio()
            self.session = nil
            phase = .idle
            if let sessionID { await store.openAfterVoice(sessionID) }
        }
    }

    /// Called when the room drops on its own (Fo ended the call or the network went away).
    func remoteEnded(store: ChatStore) {
        guard phase == .live else { return }
        hangUp(store: store)
    }

    func dismiss() {
        attempt = UUID()
        stopMonitor()
        let session = self.session
        self.session = nil
        phase = .idle
        Task { await session?.end(); Self.restoreAudio() }
    }

    private func fail(_ message: String, _ ticket: UUID) {
        guard attempt == ticket else { return }
        phase = .failed(message)
        stopMonitor()
        Self.restoreAudio()
    }

    /// Android's approach: watch for Fo in the room, and call it "speaking" when its audio gets loud (≥0.3), until it
    /// has stayed quiet (<0.12) for a moment. If Fo leaves after joining, the call is over.
    private func startMonitor(_ session: Session) {
        stopMonitor()
        let meter = AgentLevelMeter()
        self.meter = meter
        monitor = Task { [weak self] in
            var goneSince: Date?
            var quietSince: Date?
            while !Task.isCancelled {
                guard let self else { return }
                let room = session.room
                let fo = room.agentParticipants.values.first ?? room.remoteParticipants.values.first
                if let fo {
                    goneSince = nil
                    if !agentJoined { agentJoined = true }
                    if let track = fo.audioTracks.compactMap({ $0.track as? RemoteAudioTrack }).first, track !== meteredTrack {
                        meteredTrack?.remove(audioRenderer: meter)
                        track.add(audioRenderer: meter)
                        meteredTrack = track
                    }
                } else if agentJoined {
                    // Fo left (e.g. it ended the call) but the room is still open: end it here too, after a short grace.
                    goneSince = goneSince ?? .now
                    if Date.now.timeIntervalSince(goneSince!) > 2, let store {
                        remoteEnded(store: store)
                        return
                    }
                }
                let level = meter.level
                if level >= 0.3 {
                    quietSince = nil
                    if !agentSpeaking { agentSpeaking = true }
                } else if agentSpeaking, level < 0.12 {
                    quietSince = quietSince ?? .now
                    if Date.now.timeIntervalSince(quietSince!) > 0.7 { agentSpeaking = false; quietSince = nil }
                } else {
                    quietSince = nil
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func stopMonitor() {
        monitor?.cancel()
        monitor = nil
        if let meter { meteredTrack?.remove(audioRenderer: meter) }
        meteredTrack = nil
        meter = nil
        agentSpeaking = false
    }

    /// Audio setup for a call.
    ///
    /// Apple's Voice Processing I/O is turned off: on the Mac it builds its own mic+speaker device, which pulls
    /// Bluetooth headphones into their low-quality call profile and ducks other audio. LiveKit then uses WebRTC's
    /// software echo cancellation, noise suppression and gain control instead.
    ///
    /// Without it, LiveKit's audio engine follows the Mac's default input and output, so for the length of the call
    /// the default input is set to the mic picked in Fo (Automatic: the built-in mic rather than a Bluetooth headset
    /// mic). The previous default comes back when the call ends. Runs off the main thread so the window never hangs.
    static func applyMicrophone() {
        guard let wanted = Microphones.shared.resolved else { return }
        let id = wanted.id
        Task.detached(priority: .userInitiated) { await AudioRouting.shared.route(to: id) }
    }

    static func prepareAudio() async {
        guard let wanted = Microphones.shared.resolved else { return }
        let id = wanted.id
        await Task.detached(priority: .userInitiated) {
            let manager = AudioManager.shared
            if manager.isPlatformVoiceProcessingAllowed { try? manager.setPlatformVoiceProcessingAllowed(false) }
            manager.duckingLevel = .min
            await AudioRouting.shared.route(to: id)
        }.value
    }

    /// Puts the Mac's own default input back after a call.
    static func restoreAudio() {
        Task.detached(priority: .userInitiated) { await AudioRouting.shared.restore() }
    }

    /// "Listening", "Fo is speaking", … shared by the full call screen and the call bar.
    static func status(_ session: Session, call: VoiceCall) -> String {
        if call.muted { return "Muted" }
        // If Fo ever publishes LiveKit's agent state, use it.
        switch session.agent.agentState {
        case .listening: return "Listening"
        case .thinking: return "Thinking…"
        case .speaking: return "Fo is speaking"
        default: break
        }
        guard call.agentJoined else { return "Waiting for Fo…" }
        return call.agentSpeaking ? "Fo is speaking" : "Listening"
    }

    /// Fo is talking, by either signal.
    static func speaking(_ session: Session, call: VoiceCall) -> Bool {
        call.agentSpeaking || session.agent.agentState == .speaking
    }

    private static func microphoneAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }
}

struct VoiceCallView: View {
    let call: VoiceCall
    let store: ChatStore

    var body: some View {
        ZStack {
            FoColors.canvas.ignoresSafeArea()
            if let session = call.session, call.phase == .live || call.phase == .ending {
                LiveVoiceView(call: call, store: store, session: session)
            } else {
                VStack(spacing: 18) {
                    FoAvatar(size: 112)
                    switch call.phase {
                    case .failed(let message):
                        Text(message)
                            .font(.inter(15))
                            .foregroundStyle(FoColors.muted)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 380)
                        HStack(spacing: 10) {
                            pill("Close", filled: false) { call.dismiss() }
                            pill("Try Again", filled: true) { call.start(with: store) }
                        }
                    default:
                        Text("Connecting to Fo…").font(.inter(15)).foregroundStyle(FoColors.muted)
                        ProgressView().controlSize(.small)
                        pill("Cancel", filled: false) { call.hangUp(store: store) }
                    }
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if call.phase == .live || call.phase == .preparing {
                Button { call.minimized = true } label: {
                    Image(systemName: "chevron.down").font(.system(size: 14, weight: .semibold))
                        .frame(width: 36, height: 36).background(FoColors.field, in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(FoColors.text)
                .padding(.top, 18).padding(.leading, 18)
                .help("Minimize call (Esc). The call keeps going while you use the app.")
                .accessibilityLabel("Minimize call")
            }
        }
        .foregroundStyle(FoColors.text)
        .onExitCommand {
            if call.phase == .live || call.phase == .preparing { call.minimized = true } else { call.dismiss() }
        }
    }

    private func pill(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.inter(14, .medium))
                .foregroundStyle(filled ? FoColors.canvas : FoColors.text)
                .padding(.horizontal, 18)
                .frame(height: 36)
                .background(filled ? FoColors.text : FoColors.field, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct LiveVoiceView: View {
    let call: VoiceCall
    let store: ChatStore
    @ObservedObject var session: Session

    private var state: AgentState? { session.agent.agentState }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 40)
            ZStack {
                Pulse(active: VoiceCall.speaking(session, call: call))
                FoAvatar(size: 132)
                    .scaleEffect(VoiceCall.speaking(session, call: call) ? 1.04 : 1)
                    .animation(.easeInOut(duration: 0.35), value: VoiceCall.speaking(session, call: call))
            }
            .frame(width: 240, height: 240)
            Text(status)
                .font(.inter(15))
                .foregroundStyle(FoColors.muted)
                .padding(.top, 6)
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.2), value: status)
                .accessibilityAddTraits(.updatesFrequently)
            if call.captionsVisible {
                captions
                    .padding(.top, 28)
                    .frame(maxWidth: 560)
            }
            Spacer(minLength: 24)
            controls.padding(.bottom, 32)
        }
        .padding(.horizontal, 24)
    }

    private var status: String { VoiceCall.status(session, call: call) }

    /// The last few lines, newest at the bottom. Fo's words are bright; yours are muted.
    private var captions: some View {
        let recent = session.messages.suffix(4).compactMap { message -> (String, String, Bool)? in
            switch message.content {
            case .agentTranscript(let text): text.isEmpty ? nil : (message.id, text, true)
            case .userTranscript(let text): text.isEmpty ? nil : (message.id, text, false)
            case .userInput: nil
            }
        }
        return VStack(alignment: .center, spacing: 10) {
            ForEach(recent, id: \.0) { _, text, fromFo in
                Text(text)
                    .font(.inter(fromFo ? 17 : 15))
                    .foregroundStyle(fromFo ? FoColors.text : FoColors.muted)
                    .multilineTextAlignment(.center)
                    .foLines(fromFo ? 17 : 15, lineHeight: fromFo ? 25 : 22)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: recent.map(\.1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Captions")
    }

    private var controls: some View {
        HStack(spacing: 18) {
            round(call.muted ? "mic.slash.fill" : "mic.fill", label: call.muted ? "Unmute" : "Mute",
                  fill: call.muted ? FoColors.text : FoColors.field, tint: call.muted ? FoColors.canvas : FoColors.text) {
                call.toggleMute()
            }
            .keyboardShortcut("m", modifiers: [])
            round("captions.bubble", label: call.captionsVisible ? "Hide captions" : "Show captions",
                  fill: FoColors.field, tint: call.captionsVisible ? FoColors.text : FoColors.muted) {
                call.captionsVisible.toggle()
            }
            Menu {
                MicrophoneMenuItems()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(FoColors.text)
                    .frame(width: 56, height: 56)
                    .background(FoColors.field, in: Circle())
                    .contentShape(Circle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Microphone")
            .help("Choose microphone")
            round("phone.down.fill", label: "End conversation", fill: Color(red: 0.86, green: 0.2, blue: 0.2), tint: .white) {
                call.hangUp(store: store)
            }
            .keyboardShortcut(.cancelAction)
        }
    }

    private func round(_ symbol: String, label: String, fill: Color, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 56, height: 56)
                .background(fill, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// Soft rings that breathe while Fo speaks.
private struct Pulse: View {
    let active: Bool

    var body: some View {
        TimelineView(.animation(paused: !active)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(0..<2) { ring in
                    let phase = (t * 0.8 + Double(ring) * 0.5).truncatingRemainder(dividingBy: 1)
                    Circle()
                        .stroke(FoColors.text.opacity(active ? 0.18 * (1 - phase) : 0), lineWidth: 2)
                        .frame(width: 132 + 90 * phase, height: 132 + 90 * phase)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Remembers the Mac's default input while a call borrows it, and puts it back afterwards (also on quit).
actor AudioRouting {
    static let shared = AudioRouting()
    private var original: AudioDeviceID?
    private var applied: AudioDeviceID?
    private var observer: (any NSObjectProtocol)?

    func route(to id: AudioDeviceID) {
        guard let current = Microphones.systemDefaultInput, current != id else { return }
        if original == nil { original = current }
        if Microphones.setSystemDefaultInput(id) { applied = id }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                              object: nil, queue: nil) { _ in AudioRouting.restoreNow() }
        }
    }

    /// Puts the previous default input back, unless it was a Bluetooth headset mic: making that the default again
    /// lets the next thing that listens to the default input flip the headphones into call quality (seen on a
    /// WH-1000XM6), so the built-in mic stays the default instead. Waits for the audio engine to finish stopping.
    func restore() async {
        let original = self.original, applied = self.applied
        self.original = nil
        self.applied = nil
        // Leave it alone if someone changed the default input during the call.
        guard let original, let applied, Microphones.systemDefaultInput == applied,
              !Microphones.isBluetooth(original) else { return }
        try? await Task.sleep(for: .seconds(1.5))
        guard Microphones.systemDefaultInput == applied else { return }
        Microphones.setSystemDefaultInput(original)
    }

    /// Synchronous variant for app termination.
    nonisolated static func restoreNow() {
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached { await AudioRouting.shared.restore(); semaphore.signal() }
        _ = semaphore.wait(timeout: .now() + 1)
    }
}

/// Keeps an eye on a live call wherever it's shown: ends it when the room drops, and follows mic changes.
struct CallWatcher: View {
    let call: VoiceCall
    let store: ChatStore
    @ObservedObject var session: Session

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onChange(of: session.isConnected) { _, connected in
                if !connected { call.remoteEnded(store: store) }
            }
            .onChange(of: Microphones.shared.choice) { _, _ in VoiceCall.applyMicrophone() }
            .accessibilityHidden(true)
    }
}

/// The minimized call: a pill at the top of the window while you use the rest of the app. Click it to go back.
struct CallBar: View {
    let call: VoiceCall
    let store: ChatStore
    @ObservedObject var session: Session
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Button { call.minimized = false } label: {
                HStack(spacing: 10) {
                    ZStack(alignment: .bottomTrailing) {
                        FoAvatar(size: 28)
                            .scaleEffect(VoiceCall.speaking(session, call: call) ? 1.08 : 1)
                            .animation(.easeInOut(duration: 0.35), value: VoiceCall.speaking(session, call: call))
                        Circle().fill(Color.green).frame(width: 8, height: 8)
                            .overlay(Circle().stroke(FoColors.field, lineWidth: 2))
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Call with Fo").font(.inter(13, .semibold))
                        Text(VoiceCall.status(session, call: call)).font(.inter(12)).foregroundStyle(FoColors.muted)
                            .contentTransition(.opacity)
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show call")
            .accessibilityLabel("Show call with Fo, \(VoiceCall.status(session, call: call))")
            small(call.muted ? "mic.slash.fill" : "mic.fill", label: call.muted ? "Unmute" : "Mute",
                  fill: call.muted ? FoColors.text : FoColors.canvas.opacity(0.6), tint: call.muted ? FoColors.canvas : FoColors.text) {
                call.toggleMute()
            }
            Menu { MicrophoneMenuItems() } label: {
                Image(systemName: "chevron.up").font(.system(size: 11, weight: .semibold))
                    .frame(width: 32, height: 32).background(FoColors.canvas.opacity(0.6), in: Circle()).contentShape(Circle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(FoColors.text)
            .help("Choose microphone").accessibilityLabel("Microphone")
            Button { call.hangUp(store: store) } label: {
                Label("End", systemImage: "phone.down.fill").font(.inter(13, .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(height: 32)
                    .background(Color(red: 0.86, green: 0.2, blue: 0.2), in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("End call").accessibilityLabel("End call")
        }
        .padding(.leading, 8).padding(.trailing, 8)
        .frame(height: 48)
        .frame(maxWidth: 460)
        .background(hovering ? FoColors.line : FoColors.field, in: Capsule())
        .overlay(Capsule().strokeBorder(FoColors.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .onHover { hovering = $0 }
        .foregroundStyle(FoColors.text)
    }

    private func small(_ symbol: String, label: String, fill: Color, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(tint)
                .frame(width: 32, height: 32).background(fill, in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label).accessibilityLabel(label)
    }
}

/// App-wide view of the call, for the menu bar: whether one is on, and how to show or end it.
@MainActor
@Observable
final class CallStatus {
    static let shared = CallStatus()
    var active = false
    var show: (() -> Void)?
    var end: (() -> Void)?
}

/// How loud Fo's incoming audio is, 0…1 (−60 dB…0 dB), measured from the decoded frames of its track.
final class AgentLevelMeter: NSObject, AudioRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Float = 0
    private var updated = Date.distantPast

    /// Falls to zero if no audio has arrived lately.
    var level: Float { lock.withLock { Date.now.timeIntervalSince(updated) < 0.3 ? value : 0 } }

    func render(pcmBuffer: AVAudioPCMBuffer) {
        let frames = Int(pcmBuffer.frameLength)
        guard frames > 0 else { return }
        var sum: Float = 0
        if let data = pcmBuffer.floatChannelData {
            let samples = data[0]
            for i in 0..<frames { sum += samples[i] * samples[i] }
        } else if let data = pcmBuffer.int16ChannelData {
            let samples = data[0]
            for i in 0..<frames { let v = Float(samples[i]) / 32768; sum += v * v }
        } else {
            return
        }
        let rms = (sum / Float(frames)).squareRoot()
        let db = 20 * log10(max(rms, 1e-6))
        let normalized = min(max((db + 60) / 60, 0), 1)
        lock.withLock { value = normalized; updated = .now }
    }
}
