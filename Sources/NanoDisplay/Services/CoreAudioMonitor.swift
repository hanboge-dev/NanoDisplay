import Foundation
import CoreAudio

public final class CoreAudioMonitor {
    public static let shared = CoreAudioMonitor()

    private let listenerQueue = DispatchQueue(label: "local.nanodisplay.coreaudio.listener", qos: .utility)
    private var isObservingAudio = false

    private init() {}

    /// Observes macOS default audio output & device list changes off the main thread so MediaKeyController
    /// can always rely on a zero-blocking cached routing snapshot.
    public func startObservingDefaultOutputChange(_ handler: @escaping () -> Void) {
        guard !isObservingAudio else { return }
        isObservingAudio = true

        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDevices
        ]
        for sel in selectors {
            var addr = AudioObjectPropertyAddress(
                mSelector: sel,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                listenerQueue
            ) { _, _ in
                DispatchQueue.main.async {
                    handler()
                }
            }
        }
    }

    public struct OutputDeviceInfo: Identifiable, Equatable {
        public let id: AudioDeviceID
        public let name: String
        public let isDisplayAudio: Bool
        public let hasNativeVolumeControl: Bool
        public let isDefault: Bool
        public let transportKey: String

        public var transportLabel: String {
            L(transportKey)
        }
    }

    public func listOutputDevices() -> [OutputDeviceInfo] {
        var defaultOut = AudioDeviceID(0)
        var dSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        var defAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defAddr, 0, nil, &dSize, &defaultOut)

        var propSize: UInt32 = 0
        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &devicesAddr, 0, nil, &propSize) == noErr,
              propSize > 0 else {
            return []
        }

        let count = Int(propSize) / MemoryLayout<AudioDeviceID>.size
        var devIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &devicesAddr, 0, nil, &propSize, &devIDs) == noErr else {
            return []
        }

        var result: [OutputDeviceInfo] = []
        for devID in devIDs {
            var streamSize: UInt32 = 0
            var sAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectGetPropertyDataSize(devID, &sAddr, 0, nil, &streamSize)
            if streamSize == 0 { continue }

            if let info = inspectOutputDevice(devID, isDefault: devID == defaultOut) {
                result.append(info)
            }
        }
        return result.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            if lhs.isDisplayAudio != rhs.isDisplayAudio { return lhs.isDisplayAudio }
            return lhs.name < rhs.name
        }
    }

    @discardableResult
    public func setDefaultOutputDevice(_ deviceID: AudioDeviceID) -> Bool {
        var dev = deviceID
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var outAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let ok = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &outAddr, 0, nil, size, &dev) == noErr
        var sysAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &sysAddr, 0, nil, size, &dev)
        return ok
    }

    public func currentDefaultOutputDevice() -> OutputDeviceInfo? {
        var devID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devID) == noErr,
              devID != kAudioObjectUnknown else {
            return nil
        }
        return inspectOutputDevice(devID, isDefault: true)
    }

    private func inspectOutputDevice(_ devID: AudioDeviceID, isDefault: Bool) -> OutputDeviceInfo? {
        var cfName: Unmanaged<CFString>?
        var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var nameAddr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(devID, &nameAddr, 0, nil, &nameSize, &cfName)
        let name = (cfName?.takeRetainedValue() as String?) ?? ""
        guard !name.isEmpty else { return nil }

        var transport: UInt32 = 0
        var tSize = UInt32(MemoryLayout<UInt32>.size)
        var tAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(devID, &tAddr, 0, nil, &tSize, &transport)
        let isDisplayAudio = (transport == kAudioDeviceTransportTypeDisplayPort)
            || (transport == kAudioDeviceTransportTypeHDMI)

        let transportKey: String
        switch transport {
        case kAudioDeviceTransportTypeDisplayPort: transportKey = "sound.transport.dp"
        case kAudioDeviceTransportTypeHDMI: transportKey = "sound.transport.hdmi"
        case kAudioDeviceTransportTypeBuiltIn: transportKey = "sound.transport.builtin"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: transportKey = "sound.transport.bluetooth"
        case kAudioDeviceTransportTypeUSB: transportKey = "sound.transport.usb"
        case kAudioDeviceTransportTypeAirPlay: transportKey = "sound.transport.airplay"
        case kAudioDeviceTransportTypeVirtual: transportKey = "sound.transport.virtual"
        default: transportKey = "sound.transport.external"
        }

        let hasNativeVol = nativeVolumeElement(for: devID) != nil

        return OutputDeviceInfo(
            id: devID,
            name: name,
            isDisplayAudio: isDisplayAudio,
            hasNativeVolumeControl: hasNativeVol,
            isDefault: isDefault,
            transportKey: transportKey
        )
    }

    private func nativeVolumeElement(for devID: AudioDeviceID) -> UInt32? {
        for elem: UInt32 in [0, 1] {
            var vAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: elem
            )
            if AudioObjectHasProperty(devID, &vAddr) {
                var settable: DarwinBoolean = false
                if AudioObjectIsPropertySettable(devID, &vAddr, &settable) == noErr, settable.boolValue {
                    return elem
                }
            }
        }
        return nil
    }

    // MARK: - Native CoreAudio System Volume (used automatically for built-in / Bluetooth / USB / 3.5mm speakers)

    public func getNativeVolumePercent() -> (volume: Int, muted: Bool, deviceName: String)? {
        guard let output = currentDefaultOutputDevice(),
              output.hasNativeVolumeControl,
              let elem = nativeVolumeElement(for: output.id) else {
            return nil
        }

        var vol: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var vAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: elem
        )
        guard AudioObjectGetPropertyData(output.id, &vAddr, 0, nil, &size, &vol) == noErr else {
            return nil
        }

        var muted = false
        for mElem: UInt32 in [0, 1] {
            var mAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: mElem
            )
            if AudioObjectHasProperty(output.id, &mAddr) {
                var mVal: UInt32 = 0
                var mSize = UInt32(MemoryLayout<UInt32>.size)
                if AudioObjectGetPropertyData(output.id, &mAddr, 0, nil, &mSize, &mVal) == noErr {
                    muted = (mVal != 0)
                    break
                }
            }
        }

        let pct = Int((min(max(vol, 0), 1) * 100.0).rounded())
        return (pct, muted, output.name)
    }

    @discardableResult
    public func setNativeVolumePercent(_ percent: Int) -> Bool {
        guard let output = currentDefaultOutputDevice(), output.hasNativeVolumeControl else {
            return false
        }
        var scalar = Float32(min(max(percent, 0), 100)) / 100.0
        let size = UInt32(MemoryLayout<Float32>.size)
        var anySet = false

        var masterAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: 0
        )
        if AudioObjectHasProperty(output.id, &masterAddr) {
            var settable: DarwinBoolean = false
            if AudioObjectIsPropertySettable(output.id, &masterAddr, &settable) == noErr, settable.boolValue {
                if AudioObjectSetPropertyData(output.id, &masterAddr, 0, nil, size, &scalar) == noErr {
                    anySet = true
                }
            }
        }

        if !anySet {
            for ch: UInt32 in [1, 2] {
                var chAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioObjectPropertyScopeOutput,
                    mElement: ch
                )
                if AudioObjectHasProperty(output.id, &chAddr) {
                    var settable: DarwinBoolean = false
                    if AudioObjectIsPropertySettable(output.id, &chAddr, &settable) == noErr, settable.boolValue {
                        if AudioObjectSetPropertyData(output.id, &chAddr, 0, nil, size, &scalar) == noErr {
                            anySet = true
                        }
                    }
                }
            }
        }
        return anySet
    }

    @discardableResult
    public func setNativeMute(_ muted: Bool) -> Bool {
        guard let output = currentDefaultOutputDevice(), output.hasNativeVolumeControl else {
            return false
        }
        var val: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        for elem: UInt32 in [0, 1, 2] {
            var mAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: elem
            )
            if AudioObjectHasProperty(output.id, &mAddr) {
                var settable: DarwinBoolean = false
                if AudioObjectIsPropertySettable(output.id, &mAddr, &settable) == noErr, settable.boolValue {
                    _ = AudioObjectSetPropertyData(output.id, &mAddr, 0, nil, size, &val)
                    if elem == 0 { return true }
                }
            }
        }
        return true
    }

    /// Returns the DisplayInfo matching the active HDMI/DP audio output if macOS lacks native volume control for it.
    public func ddcAudioTargetDisplay(from displays: [DisplayInfo]) -> DisplayInfo? {
        guard let output = currentDefaultOutputDevice() else { return nil }
        guard output.isDisplayAudio && !output.hasNativeVolumeControl else { return nil }

        if let exact = displays.first(where: { !$0.isBuiltin && $0.name.caseInsensitiveCompare(output.name) == .orderedSame }) {
            return exact
        }
        if let partial = displays.first(where: {
            !$0.isBuiltin && (output.name.localizedCaseInsensitiveContains($0.name) || $0.name.localizedCaseInsensitiveContains(output.name))
        }) {
            return partial
        }
        let externals = displays.filter { !$0.isBuiltin }
        if externals.count == 1 {
            return externals[0]
        }
        return nil
    }
}
