import CoreAudio
import Observation
import SwiftUI

/// The Mac's input devices and the one Fo should use for voice and dictation.
///
/// Using a Bluetooth headset's microphone switches the headset to its low-quality call profile, which makes
/// everything else playing in it sound choppy. So "Automatic" uses the system's input unless that's a
/// Bluetooth mic, in which case it picks the built-in microphone and the headphones keep full-quality audio.
@MainActor
@Observable
final class Microphones {
    static let shared = Microphones()

    struct Device: Identifiable, Hashable {
        let id: AudioDeviceID
        let uid: String
        let name: String
        let bluetooth: Bool
        let builtIn: Bool
    }

    private(set) var devices: [Device] = []
    /// The chosen device's UID, or "" for Automatic.
    var choice: String = UserDefaults.standard.string(forKey: "audio.inputUID") ?? "" {
        didSet { UserDefaults.standard.set(choice, forKey: "audio.inputUID") }
    }

    private init() {
        reload()
        var address = Self.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in
            Task { @MainActor in Microphones.shared.reload() }
        }
        var defaultInput = Self.address(kAudioHardwarePropertyDefaultInputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultInput, .main) { _, _ in
            Task { @MainActor in Microphones.shared.reload() }
        }
    }

    func reload() {
        devices = Self.inputDevices()
    }

    /// The device Fo will use right now.
    var resolved: Device? { resolve(choice) }

    func resolve(_ choice: String) -> Device? {
        if !choice.isEmpty, let chosen = devices.first(where: { $0.uid == choice }) { return chosen }
        let system = Self.defaultInputID().flatMap { id in devices.first { $0.id == id } }
        if let system, !system.bluetooth { return system }
        return devices.first(where: \.builtIn) ?? devices.first(where: { !$0.bluetooth }) ?? system
    }

    /// Label for the Automatic option, naming what it resolves to.
    var automaticLabel: String { resolve("").map { "Automatic (\($0.name))" } ?? "Automatic" }

    // MARK: CoreAudio

    nonisolated private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// The system's default input right now.
    nonisolated static var systemDefaultInput: AudioDeviceID? { defaultInputID() }

    /// Sets the system's default input. Returns false if macOS refused.
    @discardableResult
    nonisolated static func setSystemDefaultInput(_ id: AudioDeviceID) -> Bool {
        var value = id
        var address = address(kAudioHardwarePropertyDefaultInputDevice)
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                          UInt32(MemoryLayout<AudioDeviceID>.size), &value) == noErr
    }

    nonisolated static func isBluetooth(_ id: AudioDeviceID) -> Bool {
        let transport = transportType(id)
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    nonisolated private static func defaultInputID() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = address(kAudioHardwarePropertyDefaultInputDevice)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != 0 ? id : nil
    }

    private static func inputDevices() -> [Device] {
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard inputChannels(id) > 0, let uid = string(id, kAudioDevicePropertyDeviceUID),
                  let name = string(id, kAudioObjectPropertyName) else { return nil }
            let transport = transportType(id)
            // Skip aggregate devices: macOS creates hidden ones for voice processing and default-device routing
            // (named after the speakers/headphones), and they aren't microphones you'd pick.
            if transport == kAudioDeviceTransportTypeAggregate { return nil }
            return Device(id: id, uid: uid, name: name,
                          bluetooth: transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE,
                          builtIn: transport == kAudioDeviceTransportTypeBuiltIn)
        }
    }

    private static func inputChannels(_ id: AudioDeviceID) -> Int {
        var address = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    nonisolated private static func transportType(_ id: AudioDeviceID) -> UInt32 {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = address(kAudioDevicePropertyTransportType)
        AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
        return value
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

/// A menu listing Automatic plus every input device; shared by the composer, the call screen and Settings.
struct MicrophoneMenuItems: View {
    @Bindable var mics = Microphones.shared

    var body: some View {
        Picker("Microphone", selection: $mics.choice) {
            Text(mics.automaticLabel).tag("")
            ForEach(mics.devices) { device in
                Text(Self.label(device)).tag(device.uid)
            }
        }
        .pickerStyle(.inline)
    }

    /// Bluetooth headsets share one name for their speaker and mic, so say it's the mic, and that it lowers quality.
    static func label(_ device: Microphones.Device) -> String {
        guard device.bluetooth else { return device.name }
        let mic = device.name.localizedCaseInsensitiveContains("mic") ? device.name : "\(device.name) microphone"
        return "\(mic) (lowers headphone quality)"
    }
}
