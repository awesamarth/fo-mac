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

    private(set) var phase: Phase = .idle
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
                Self.applyMicrophone()
                await session.start()
                guard attempt == ticket else { await session.end(); return }
                if let error = session.error {
                    fail(error.localizedDescription, ticket)
                    await session.end()
                } else {
                    phase = .live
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
        let session = self.session
        let sessionID = self.sessionID
        Task {
            await session?.end()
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
        let session = self.session
        self.session = nil
        phase = .idle
        Task { await session?.end() }
    }

    private func fail(_ message: String, _ ticket: UUID) {
        guard attempt == ticket else { return }
        phase = .failed(message)
    }

    /// Uses the microphone picked in Fo (Automatic avoids Bluetooth headset mics, which drop the headphones into
    /// low-quality call audio) and keeps LiveKit's ducking of other audio to a minimum.
    static func applyMicrophone() {
        let manager = AudioManager.shared
        manager.duckingLevel = .min
        guard let wanted = Microphones.shared.resolved else { return }
        if let device = manager.inputDevices.first(where: { $0.deviceId == wanted.uid })
            ?? manager.inputDevices.first(where: { $0.name == wanted.name }) {
            manager.inputDevice = device
        }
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
        .foregroundStyle(FoColors.text)
        .onExitCommand { if call.phase != .live { call.dismiss() } }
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
                Pulse(active: state == .speaking)
                FoAvatar(size: 132)
                    .scaleEffect(state == .speaking ? 1.04 : 1)
                    .animation(.easeInOut(duration: 0.35), value: state)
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
        .onChange(of: session.isConnected) { _, connected in
            if !connected { call.remoteEnded(store: store) }
        }
        .onChange(of: Microphones.shared.choice) { _, _ in VoiceCall.applyMicrophone() }
    }

    private var status: String {
        if call.muted { return "Muted" }
        switch state {
        case .listening: return "Listening"
        case .thinking: return "Thinking…"
        case .speaking: return "Fo is speaking"
        case .initializing, .idle, .none: return session.agent.isPending ? "Waiting for Fo…" : "Connected"
        }
    }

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
