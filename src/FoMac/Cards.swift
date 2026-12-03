import AppKit
import AVFoundation
import FoCore
import Observation
import SwiftUI

typealias ArtifactLink = @MainActor (_ artifactID: String, _ audio: Bool) async throws -> URL

/// Downloads an artifact to ~/Downloads under a unique name, like the web's direct download.
enum ArtifactDownload {
    static func save(_ remote: URL, as name: String) async throws -> URL {
        let (temporary, response) = try await URLSession.shared.download(from: remote)
        guard (response as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) ?? false else {
            throw URLError(.badServerResponse)
        }
        let folder = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let base = (clean as NSString).deletingPathExtension
        let ext = (clean as NSString).pathExtension
        var destination = folder.appendingPathComponent(clean.isEmpty ? "Fo download" : clean)
        var copy = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(copy)" : "\(base) \(copy).\(ext)")
            copy += 1
        }
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }
}

// MARK: File

/// Opens an artifact like Fo web's preview: fetched once into a temporary folder, then shown by the Mac's
/// default app for it (Preview for PDFs and images, QuickTime for media, …).
enum ArtifactOpen {
    @MainActor private static var opened: [String: URL] = [:]

    @MainActor
    static func open(_ file: FileArtifact, link: ArtifactLink) async throws {
        if let local = opened[file.artifactID], FileManager.default.fileExists(atPath: local.path) {
            NSWorkspace.shared.open(local)
            return
        }
        let remote = try await link(file.artifactID, false)
        let (temporary, response) = try await URLSession.shared.download(from: remote)
        guard (response as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) ?? false else {
            throw URLError(.badServerResponse)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Fo Files/\(file.artifactID)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = file.filename.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let local = folder.appendingPathComponent(name.isEmpty ? "Fo file" : name)
        try? FileManager.default.removeItem(at: local)
        try FileManager.default.moveItem(at: temporary, to: local)
        opened[file.artifactID] = local
        NSWorkspace.shared.open(local)
    }
}

struct FileCardView: View {
    let file: FileArtifact
    let link: ArtifactLink

    var body: some View {
        if file.isImage {
            ImageCardView(file: file, link: link)
        } else if file.isAudio {
            AudioFileCardView(file: file, link: link)
        } else {
            DocumentFileCardView(file: file, link: link)
        }
    }

    static func size(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let units = ["KB", "MB", "GB"]
        var value = Double(bytes) / 1024
        var unit = 0
        while value >= 1024, unit < units.count - 1 { value /= 1024; unit += 1 }
        return String(format: value < 10 ? "%.1f %@" : "%.0f %@", value, units[unit])
    }

    static func subtitle(_ file: FileArtifact) -> String {
        guard let bytes = file.byteSize else { return file.kindLabel }
        return "\(file.kindLabel) · \(size(bytes))"
    }
}

/// Download to ~/Downloads (Fo web's download button), shown beside each file.
private struct DownloadButton: View {
    let file: FileArtifact
    let link: ArtifactLink
    @Binding var failed: String?
    @State private var busy = false

    var body: some View {
        Button {
            busy = true
            failed = nil
            Task {
                defer { busy = false }
                do {
                    let saved = try await ArtifactDownload.save(try await link(file.artifactID, false), as: file.filename)
                    NSWorkspace.shared.activateFileViewerSelecting([saved])
                } catch {
                    failed = "Couldn’t download. Try again."
                }
            }
        } label: {
            Group {
                if busy { ProgressView().controlSize(.small) }
                else { Image(systemName: "arrow.down.to.line").font(.system(size: 14)) }
            }
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(FoColors.muted)
        .disabled(busy)
        .help("Download \(file.filename)")
        .accessibilityLabel("Download \(file.filename)")
    }
}

private struct DocumentFileCardView: View {
    let file: FileArtifact
    let link: ArtifactLink
    @State private var opening = false
    @State private var failed: String?

    var body: some View {
        HStack(spacing: 6) {
            Button(action: open) {
                HStack(spacing: 10) {
                    Image(systemName: file.isVideo ? "film" : "doc.text")
                        .font(.system(size: 15))
                        .frame(width: 36, height: 36)
                        .background(FoColors.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(file.filename).font(.inter(14, .medium)).lineLimit(1)
                        Text(failed ?? FileCardView.subtitle(file))
                            .font(.inter(12))
                            .foregroundStyle(failed == nil ? FoColors.muted : FoColors.warning)
                    }
                    if opening { ProgressView().controlSize(.small).padding(.leading, 4) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(opening)
            .help("Open \(file.filename)")
            .accessibilityLabel("\(file.filename), \(FileCardView.subtitle(file)). Open")
            DownloadButton(file: file, link: link, failed: $failed)
        }
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .fixedSize()
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(FoColors.line, lineWidth: 1))
    }

    private func open() {
        opening = true
        failed = nil
        Task {
            defer { opening = false }
            do { try await ArtifactOpen.open(file, link: link) } catch { failed = "Couldn’t open. Try again." }
        }
    }
}

/// Fo web shows images inline; click opens the full image.
private struct ImageCardView: View {
    let file: FileArtifact
    let link: ArtifactLink
    @State private var image: NSImage?
    @State private var failed = false
    @State private var downloadError: String?

    var body: some View {
        if failed {
            DocumentFileCardView(file: file, link: link)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Button { Task { try? await ArtifactOpen.open(file, link: link) } } label: {
                    Group {
                        if let image {
                            Image(nsImage: image).resizable().scaledToFit()
                        } else {
                            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(FoColors.field)
                                .frame(width: 240, height: 160)
                                .overlay(ProgressView().controlSize(.small))
                        }
                    }
                    .frame(maxWidth: 240, maxHeight: 320, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(FoColors.line, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Open \(file.filename)")
                .accessibilityLabel("Image \(file.filename). Open")
                HStack(spacing: 4) {
                    Text(downloadError ?? file.filename).font(.inter(12))
                        .foregroundStyle(downloadError == nil ? FoColors.muted : FoColors.warning).lineLimit(1)
                    DownloadButton(file: file, link: link, failed: $downloadError)
                }
                .frame(maxWidth: 240, alignment: .leading)
            }
            .task(id: file.artifactID) { await load() }
        }
    }

    private func load() async {
        guard image == nil else { return }
        do {
            let (data, response) = try await URLSession.shared.data(from: try await link(file.artifactID, false))
            guard (response as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) ?? false,
                  let loaded = NSImage(data: data) else { throw URLError(.cannotDecodeContentData) }
            image = loaded
        } catch {
            failed = true
        }
    }
}

/// Voice memos and other audio play in place, like Fo web's player.
private struct AudioFileCardView: View {
    let file: FileArtifact
    let link: ArtifactLink
    @State private var audio = RecordingPlayer()
    @State private var downloadError: String?

    var body: some View {
        HStack(spacing: 10) {
            Button { Task { await audio.toggle { try await link(file.artifactID, false) } } } label: {
                Group {
                    if audio.loading { ProgressView().controlSize(.small) }
                    else { Image(systemName: audio.playing ? "pause.fill" : "play.fill").font(.system(size: 13)) }
                }
                .frame(width: 36, height: 36)
                .background(FoColors.field, in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(audio.playing ? "Pause \(file.filename)" : "Play \(file.filename)")
            VStack(alignment: .leading, spacing: 1) {
                Text(file.filename).font(.inter(14, .medium)).lineLimit(1)
                Text(downloadError ?? (audio.failed ? "Voice memo unavailable"
                                       : audio.elapsed > 0 ? Duration.seconds(Int(audio.elapsed)).formatted(.time(pattern: .minuteSecond))
                                       : FileCardView.subtitle(file)))
                    .font(.inter(12))
                    .foregroundStyle(downloadError == nil && !audio.failed ? FoColors.muted : FoColors.warning)
            }
            DownloadButton(file: file, link: link, failed: $downloadError)
        }
        .padding(8)
        .fixedSize()
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(FoColors.line, lineWidth: 1))
        .onDisappear { audio.stop() }
    }
}

// MARK: Page

/// Fo web's document card: cover, title, and Open (wajo.ai/d/<id> in the browser) plus copy link.
struct PageCardView: View {
    let page: PageArtifact
    let link: ArtifactLink
    @State private var cover: NSImage?
    @State private var copied = false

    var body: some View {
        HStack(spacing: 6) {
            Button { NSWorkspace.shared.open(page.url) } label: {
                HStack(spacing: 12) {
                    Group {
                        if let cover { Image(nsImage: cover).resizable().scaledToFill() }
                        else { Image(systemName: "doc.richtext").font(.system(size: 16)).foregroundStyle(FoColors.muted) }
                    }
                    .frame(width: 40, height: 40)
                    .background(FoColors.field)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(page.title).font(.inter(14, .medium)).lineLimit(1)
                        Text("Page").font(.inter(12)).foregroundStyle(FoColors.muted)
                    }
                    if page.expired {
                        Text("Expired").font(.inter(11, .medium)).foregroundStyle(FoColors.muted)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(FoColors.field, in: Capsule())
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open \(page.title)")
            .accessibilityLabel("Page \(page.title). Open")
            iconButton(copied ? "checkmark" : "link", label: copied ? "Copied" : "Copy link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(page.url.absoluteString, forType: .string)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            }
            .disabled(page.expired)
            iconButton("arrow.up.right.square", label: "Open") { NSWorkspace.shared.open(page.url) }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 10)
        .frame(maxWidth: 520)
        .background(FoColors.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(FoColors.line, lineWidth: 1))
        .task(id: page.coverArtifactID) { await loadCover() }
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13)).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(FoColors.muted)
        .help(label)
        .accessibilityLabel(label)
    }

    private func loadCover() async {
        guard cover == nil, let id = page.coverArtifactID, !page.expired,
              let url = try? await link(id, false),
              let (data, _) = try? await URLSession.shared.data(from: url) else { return }
        cover = NSImage(data: data)
    }
}

// MARK: Call

@MainActor
@Observable
final class RecordingPlayer {
    private(set) var playing = false
    private(set) var loading = false
    private(set) var failed = false
    private(set) var elapsed: Double = 0
    var rate: Float = 1
    private var player: AVPlayer?
    private var observer: Any?
    private var ended: NSObjectProtocol?

    func toggle(_ resolve: () async throws -> URL) async {
        if playing { player?.pause(); playing = false; return }
        if let player { player.playImmediately(atRate: rate); playing = true; return }
        loading = true
        failed = false
        defer { loading = false }
        do {
            let item = AVPlayerItem(url: try await resolve())
            let player = AVPlayer(playerItem: item)
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 5), queue: .main) { [weak self] time in
                MainActor.assumeIsolated { self?.elapsed = time.seconds.isFinite ? time.seconds : 0 }
            }
            ended = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item,
                                                           queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.playing = false
                    self?.elapsed = 0
                    self?.player?.seek(to: .zero)
                }
            }
            self.player = player
            player.playImmediately(atRate: rate)
            playing = true
        } catch {
            failed = true
        }
    }

    func cycleRate() {
        rate = rate == 1 ? 1.5 : rate == 1.5 ? 2 : 1
        if playing { player?.rate = rate }
    }

    func seek(fraction: Double, duration: Double) {
        guard let player, duration > 0 else { return }
        let target = max(0, min(1, fraction)) * duration
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        elapsed = target
    }

    func stop() {
        player?.pause()
        if let observer { player?.removeTimeObserver(observer) }
        if let ended { NotificationCenter.default.removeObserver(ended) }
        observer = nil
        ended = nil
        player = nil
        playing = false
    }
}

struct CallCardView: View {
    let call: CallRecord
    let link: ArtifactLink
    @State private var audio = RecordingPlayer()
    @State private var transcriptOpen = false
    @State private var downloading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "phone.arrow.up.right")
                    .font(.system(size: 15))
                    .frame(width: 40, height: 40)
                    .background(FoColors.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(call.name ?? call.phone ?? "Phone call").font(.inter(15, .medium)).lineLimit(1)
                    Text(subtitle).font(.inter(14)).foregroundStyle(FoColors.muted).lineLimit(1)
                }
            }
            if call.hasAudio { player }
            if !call.turns.isEmpty { transcript }
        }
        .padding(16)
        .frame(width: 420, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(FoColors.line, lineWidth: 1))
        .onDisappear { audio.stop() }
    }

    private var subtitle: String {
        var parts: [String] = []
        if call.name != nil, let phone = call.phone { parts.append(phone) }
        if let date = call.startedAt {
            parts.append(date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
        }
        if !call.completed { parts.append("Not connected") }
        return parts.isEmpty ? "Call" : parts.joined(separator: " · ")
    }

    private var player: some View {
        HStack(spacing: 10) {
            Button { Task { await audio.toggle { try await link(call.artifactID, true) } } } label: {
                Group {
                    if audio.loading { ProgressView().controlSize(.small) }
                    else { Image(systemName: audio.playing ? "pause.fill" : "play.fill").font(.system(size: 11)) }
                }
                .foregroundStyle(Color.black)
                .frame(width: 28, height: 28)
                .background(Color.white, in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(audio.playing ? "Pause recording" : "Play recording")

            Waveform(seed: call.artifactID, progress: progress)
                .frame(height: 20)
                .overlay {
                    GeometryReader { geometry in
                        Color.clear.contentShape(Rectangle()).onTapGesture { location in
                            audio.seek(fraction: location.x / geometry.size.width, duration: Double(call.duration))
                        }
                    }
                }
                .accessibilityHidden(true)

            Text(Self.clock(audio.playing || audio.elapsed > 0 ? Double(call.duration) - audio.elapsed : Double(call.duration)))
                .font(.inter(12).monospacedDigit())
                .foregroundStyle(FoColors.muted)
            Button { audio.cycleRate() } label: {
                Text(audio.rate == 1 ? "1×" : audio.rate == 1.5 ? "1.5×" : "2×")
                    .font(.inter(11, .medium))
                    .padding(.horizontal, 5)
                    .frame(height: 18)
                    .background(FoColors.line.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .foregroundStyle(FoColors.muted)
            .accessibilityLabel("Playback speed")
            Button(action: download) {
                Group {
                    if downloading { ProgressView().controlSize(.mini) }
                    else { Image(systemName: "arrow.down.to.line").font(.system(size: 13)) }
                }
                .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .foregroundStyle(FoColors.muted)
            .disabled(downloading)
            .accessibilityLabel("Download recording")
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(FoColors.field, in: Capsule())
        .overlay(alignment: .bottomLeading) {
            if audio.failed {
                Text("Couldn’t load the recording.").font(.inter(12)).foregroundStyle(FoColors.warning).offset(y: 18)
            }
        }
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.easeOut(duration: 0.15)) { transcriptOpen.toggle() } } label: {
                HStack {
                    Text("Transcript").font(.inter(14)).foregroundStyle(FoColors.muted)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .medium))
                        .rotationEffect(.degrees(transcriptOpen ? 90 : 0))
                        .foregroundStyle(FoColors.muted)
                }
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(transcriptOpen ? "Expanded" : "Collapsed")
            if transcriptOpen {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(call.turns.enumerated()), id: \.offset) { _, turn in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(turn.fromFo ? "Fo" : (call.name ?? "Caller"))
                                .font(.inter(12, .semibold))
                                .foregroundStyle(FoColors.muted)
                            Text(turn.text).font(.inter(14)).foregroundLinesCompact().textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private var progress: Double {
        call.duration > 0 ? min(1, audio.elapsed / Double(call.duration)) : 0
    }

    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func download() {
        downloading = true
        Task {
            defer { downloading = false }
            let stamp = (call.startedAt ?? .now).formatted(.dateTime.year().month(.twoDigits).day(.twoDigits))
            let name = "Fo call \(call.name ?? call.phone ?? "") \(stamp).mp3".replacingOccurrences(of: "  ", with: " ")
            if let url = try? await link(call.artifactID, true), let saved = try? await ArtifactDownload.save(url, as: name) {
                NSWorkspace.shared.activateFileViewerSelecting([saved])
            }
        }
    }
}

/// Decorative bars, stable per recording, filled up to the playback position.
private struct Waveform: View {
    let seed: String
    let progress: Double

    var body: some View {
        Canvas { context, size in
            let bars = max(8, Int(size.width / 4))
            var hash = UInt64(5381)
            for byte in seed.utf8 { hash = hash &* 33 &+ UInt64(byte) }
            for index in 0..<bars {
                hash = hash &* 6364136223846793005 &+ 1442695040888963407
                let level = 0.25 + Double((hash >> 33) % 1000) / 1000 * 0.75
                let height = max(3, size.height * level)
                let rect = CGRect(x: CGFloat(index) * 4, y: (size.height - height) / 2, width: 2, height: height)
                let played = Double(index) / Double(bars) < progress
                context.fill(Path(roundedRect: rect, cornerRadius: 1),
                             with: .color(played ? FoColors.text : FoColors.muted.opacity(0.55)))
            }
        }
    }
}

private extension View {
    func foregroundLinesCompact() -> some View { foLines(14, lineHeight: 20) }
}
