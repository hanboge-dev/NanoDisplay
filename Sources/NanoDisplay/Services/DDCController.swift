import Foundation
import CoreGraphics
import IOKit
import Darwin

public enum VCPCode: UInt8 {
    case brightness = 0x10
    case contrast = 0x12
    case inputSource = 0x60
    case audioVolume = 0x62
    case audioMute = 0x8D
}

public struct DDCReadResult {
    public let current: Int
    public let maximum: Int
    public let rawReply: [UInt8]
}

public final class DDCController {
    public static let shared = DDCController()

    private typealias IOAVServiceRef = CFTypeRef
    private typealias IOAVServiceCreateFunc = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias IOAVServiceCreateWithServiceFunc = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias IOAVServiceReadI2CFunc = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias IOAVServiceWriteI2CFunc = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private let queue = DispatchQueue(label: "com.nanodisplay.ddc.serial", qos: .userInitiated)
    private var iokitHandle: UnsafeMutableRawPointer?
    private var avServiceCreate: IOAVServiceCreateFunc?
    private var avServiceCreateWithService: IOAVServiceCreateWithServiceFunc?
    private var avServiceReadI2C: IOAVServiceReadI2CFunc?
    private var avServiceWriteI2C: IOAVServiceWriteI2CFunc?

    private var cachedServices: [CGDirectDisplayID: CFTypeRef] = [:]

    private init() {
        loadIOKitSymbols()
    }

    private func loadIOKitSymbols() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else {
            return
        }
        iokitHandle = handle

        if let sym = dlsym(handle, "IOAVServiceCreate") {
            avServiceCreate = unsafeBitCast(sym, to: IOAVServiceCreateFunc.self)
        }
        if let sym = dlsym(handle, "IOAVServiceCreateWithService") {
            avServiceCreateWithService = unsafeBitCast(sym, to: IOAVServiceCreateWithServiceFunc.self)
        }
        if let sym = dlsym(handle, "IOAVServiceReadI2C") {
            avServiceReadI2C = unsafeBitCast(sym, to: IOAVServiceReadI2CFunc.self)
        }
        if let sym = dlsym(handle, "IOAVServiceWriteI2C") {
            avServiceWriteI2C = unsafeBitCast(sym, to: IOAVServiceWriteI2CFunc.self)
        }
    }

    public var isIOAVSupported: Bool {
        avServiceReadI2C != nil && avServiceWriteI2C != nil && (avServiceCreateWithService != nil || avServiceCreate != nil)
    }

    public func invalidateCache() {
        queue.async { [weak self] in
            self?.cachedServices.removeAll()
        }
    }

    // MARK: - DDC/CI Packet Helpers (pure functions, unit-testable)

    public static func makeWritePacket(vcp: UInt8, value: UInt16) -> [UInt8] {
        let high = UInt8((value >> 8) & 0xFF)
        let low = UInt8(value & 0xFF)
        var packet: [UInt8] = [0x84, 0x03, vcp, high, low, 0x00]
        var checksum: UInt8 = 0x6E ^ 0x51
        for i in 0..<5 {
            checksum ^= packet[i]
        }
        packet[5] = checksum
        return packet
    }

    public static func makeReadRequestPacket(vcp: UInt8) -> [UInt8] {
        var packet: [UInt8] = [0x82, 0x01, vcp, 0x00]
        var checksum: UInt8 = 0x6E ^ 0x51
        for i in 0..<3 {
            checksum ^= packet[i]
        }
        packet[3] = checksum
        return packet
    }

    public static func parseReadReply(_ reply: [UInt8], expectedVCP: UInt8) -> (current: Int, maximum: Int)? {
        guard reply.count >= 11 else { return nil }
        guard reply[0] == 0x6E, reply[2] == 0x02, reply[3] == 0x00, reply[4] == expectedVCP else {
            return nil
        }
        var checksum: UInt8 = 0x50
        for i in 0..<10 {
            checksum ^= reply[i]
        }
        guard checksum == reply[10] else {
            return nil
        }
        let maxVal = (Int(reply[6]) << 8) | Int(reply[7])
        let curVal = (Int(reply[8]) << 8) | Int(reply[9])
        return (curVal, maxVal)
    }

    // MARK: - Service Resolution

    private struct ProxyCandidate {
        let service: io_service_t
        let location: String
        let unit: Int?
        let productID: UInt32?
        let serialNumber: UInt32?
        let productName: String?
    }

    private func resolveAVService(for display: DisplayInfo) -> CFTypeRef? {
        if let cached = cachedServices[display.id] {
            return cached
        }
        guard !display.isBuiltin else { return nil }
        guard let createWithService = avServiceCreateWithService else {
            if let fallback = avServiceCreate?(kCFAllocatorDefault)?.takeRetainedValue() {
                cachedServices[display.id] = fallback
                return fallback
            }
            return nil
        }

        let candidates = discoverProxyCandidates()
        defer {
            for candidate in candidates {
                IOObjectRelease(candidate.service)
            }
        }

        let externalCandidates = candidates.filter { $0.location == "External" }
        let pool = externalCandidates.isEmpty ? candidates : externalCandidates

        var matchedService: io_service_t?

        // 1. Exact ProductID + Serial match
        if let exact = pool.first(where: {
            $0.productID == display.productID &&
            ($0.serialNumber == nil || display.serialNumber == 0 || $0.serialNumber == display.serialNumber)
        }) {
            matchedService = exact.service
        }

        // 2. ProductName match
        if matchedService == nil {
            if let byName = pool.first(where: { $0.productName?.caseInsensitiveCompare(display.name) == .orderedSame }) {
                matchedService = byName.service
            }
        }

        // 3. Single external proxy fallback
        if matchedService == nil, pool.count == 1 {
            matchedService = pool[0].service
        }

        // 4. Direct IOAVServiceCreate fallback if only one external display
        if let svc = matchedService,
           let avRef = createWithService(kCFAllocatorDefault, svc)?.takeRetainedValue() {
            cachedServices[display.id] = avRef
            return avRef
        }

        if let fallback = avServiceCreate?(kCFAllocatorDefault)?.takeRetainedValue() {
            cachedServices[display.id] = fallback
            return fallback
        }

        return nil
    }

    private func discoverProxyCandidates() -> [ProxyCandidate] {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("DCPAVServiceProxy") else { return [] }
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var candidates: [ProxyCandidate] = []
        var service = IOIteratorNext(iterator)
        while service != 0 {
            let props = propertiesDictionary(for: service)
            let location = props["Location"] as? String ?? ""
            let unit = props["Unit"] as? Int
            let displayAttrs = findNearbyDisplayAttributes(for: service)

            candidates.append(ProxyCandidate(
                service: service,
                location: location,
                unit: unit,
                productID: displayAttrs.productID,
                serialNumber: displayAttrs.serialNumber,
                productName: displayAttrs.productName
            ))
            service = IOIteratorNext(iterator)
        }
        return candidates
    }

    private func propertiesDictionary(for entry: io_registry_entry_t) -> [String: Any] {
        var unmanagedProps: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &unmanagedProps, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = unmanagedProps?.takeRetainedValue() as? [String: Any] else {
            return [:]
        }
        return dict
    }

    private func findNearbyDisplayAttributes(for proxy: io_service_t) -> (productID: UInt32?, serialNumber: UInt32?, productName: String?) {
        // Walk up a few ancestors looking for a dispext/IOMobileFramebuffer node with DisplayAttributes
        var current: io_registry_entry_t = proxy
        IOObjectRetain(current)
        defer { IOObjectRelease(current) }

        for _ in 0..<6 {
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS, parent != 0 else {
                break
            }
            IOObjectRelease(current)
            current = parent

            if let found = extractDisplayAttributes(fromSubtreeOf: current, maxDepth: 4) {
                return found
            }
        }
        return (nil, nil, nil)
    }

    private func extractDisplayAttributes(fromSubtreeOf entry: io_registry_entry_t, maxDepth: Int) -> (productID: UInt32?, serialNumber: UInt32?, productName: String?)? {
        let props = propertiesDictionary(for: entry)
        if let displayAttrs = props["DisplayAttributes"] as? [String: Any],
           let productAttrs = displayAttrs["ProductAttributes"] as? [String: Any] {
            let pid = (productAttrs["ProductID"] as? NSNumber)?.uint32Value
            let serial = (productAttrs["SerialNumber"] as? NSNumber)?.uint32Value
            let name = productAttrs["ProductName"] as? String
            if pid != nil || name != nil {
                return (pid, serial, name)
            }
        }
        guard maxDepth > 0 else { return nil }

        var childIterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(entry, kIOServicePlane, &childIterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(childIterator) }

        var child = IOIteratorNext(childIterator)
        while child != 0 {
            let found = extractDisplayAttributes(fromSubtreeOf: child, maxDepth: maxDepth - 1)
            IOObjectRelease(child)
            if let found {
                return found
            }
            child = IOIteratorNext(childIterator)
        }
        return nil
    }

    // MARK: - Synchronous I2C Read/Write

    public func readVCPSync(display: DisplayInfo, vcp: VCPCode, retries: Int = 4) -> DDCReadResult? {
        guard let writeI2C = avServiceWriteI2C, let readI2C = avServiceReadI2C else { return nil }
        guard let service = resolveAVService(for: display) else { return nil }

        var request = Self.makeReadRequestPacket(vcp: vcp.rawValue)
        var reply = [UInt8](repeating: 0, count: 12)

        for attempt in 0..<retries {
            if attempt > 0 {
                usleep(25_000)
            }
            let writeStatus = request.withUnsafeMutableBytes { buf -> IOReturn in
                guard let base = buf.baseAddress else { return kIOReturnBadArgument }
                return writeI2C(service, 0x37, 0x51, base, UInt32(buf.count))
            }
            if writeStatus != kIOReturnSuccess {
                continue
            }

            usleep(40_000)

            reply = [UInt8](repeating: 0, count: 12)
            let readStatus = reply.withUnsafeMutableBytes { buf -> IOReturn in
                guard let base = buf.baseAddress else { return kIOReturnBadArgument }
                return readI2C(service, 0x37, 0x51, base, UInt32(buf.count))
            }
            if readStatus != kIOReturnSuccess {
                continue
            }

            if let parsed = Self.parseReadReply(reply, expectedVCP: vcp.rawValue) {
                return DDCReadResult(current: parsed.current, maximum: parsed.maximum, rawReply: reply)
            }
        }
        return nil
    }

    @discardableResult
    public func writeVCPSync(display: DisplayInfo, vcp: VCPCode, value: UInt16, retries: Int = 3) -> Bool {
        guard let writeI2C = avServiceWriteI2C else { return false }
        guard let service = resolveAVService(for: display) else { return false }

        var packet = Self.makeWritePacket(vcp: vcp.rawValue, value: value)
        var success = false

        for attempt in 0..<retries {
            if attempt > 0 {
                usleep(45_000)
            }
            let status = packet.withUnsafeMutableBytes { buf -> IOReturn in
                guard let base = buf.baseAddress else { return kIOReturnBadArgument }
                return writeI2C(service, 0x37, 0x51, base, UInt32(buf.count))
            }
            if status == kIOReturnSuccess {
                success = true
                // VESA DDC/CI requires >= 40ms settling time after Set VCP Feature
                usleep(45_000)
                break
            }
        }
        return success
    }

    // MARK: - Async APIs

    public func readAllControls(for display: DisplayInfo, completion: @escaping (DisplayDDCState) -> Void) {
        let supportsHDR = NativeBrightnessController.shared.supportsHDR(displayID: display.id)
        let isHDR = NativeBrightnessController.shared.isHDRActive(displayID: display.id)
        let nativeCanChange = NativeBrightnessController.shared.canChangeBrightness(displayID: display.id)
        let nativeBrightnessVal = nativeCanChange
            ? NativeBrightnessController.shared.getBrightness(displayID: display.id)
            : nil

        queue.async { [weak self] in
            guard let self else { return }
            var state = DisplayDDCState()
            state.supportsHDR = supportsHDR
            state.isHDRActive = isHDR

            if let nb = nativeBrightnessVal {
                let pct = Int((nb * 100.0).rounded())
                state.brightness = DDCValue(current: pct, maximum: 100, supported: true)
                state.brightnessSource = (isHDR && !display.isBuiltin) ? .nativeHDR : .nativeApple
            }

            if display.isBuiltin {
                state.isAvailable = state.brightness.supported
                state.statusMessage = "内置显示器（macOS 原生控制）"
                state.lastUpdated = Date()
                DispatchQueue.main.async { completion(state) }
                return
            }

            let hasDDCChannel = self.isIOAVSupported && self.resolveAVService(for: display) != nil

            if hasDDCChannel {
                // Only use DDC brightness when native HDR/Apple brightness is unavailable
                if !state.brightness.supported {
                    if let b = self.readVCPSync(display: display, vcp: .brightness) {
                        state.brightness = DDCValue(current: b.current, maximum: max(b.maximum, 1), supported: true)
                        state.brightnessSource = .ddcHardware
                    }
                    usleep(15_000)
                }

                // In HDR mode, monitors lock hardware contrast (0x12)
                if isHDR {
                    state.contrastLockedByHDR = true
                    state.contrast = .unsupported
                } else {
                    if let c = self.readVCPSync(display: display, vcp: .contrast) {
                        state.contrast = DDCValue(current: c.current, maximum: max(c.maximum, 1), supported: true)
                    }
                    usleep(15_000)
                }

                if let v = self.readVCPSync(display: display, vcp: .audioVolume) {
                    state.volume = DDCValue(current: v.current, maximum: max(v.maximum, 1), supported: true)
                }
                usleep(15_000)

                if let m = self.readVCPSync(display: display, vcp: .audioMute, retries: 2) {
                    state.muteSupported = true
                    state.isMuted = (m.current == 1)
                }
                usleep(15_000)

                if let input = self.readVCPSync(display: display, vcp: .inputSource, retries: 3) {
                    state.inputSourceSupported = true
                    state.currentInputSource = UInt16(input.current & 0xFF)
                }
            }

            let anySupported = state.brightness.supported || state.contrast.supported || state.volume.supported || state.inputSourceSupported
            state.isAvailable = anySupported
            state.lastUpdated = Date()

            if isHDR && state.brightnessSource == .nativeHDR {
                state.statusMessage = hasDDCChannel
                    ? "HDR 模式：亮度由 macOS 原生实时控制，其余走 DDC/CI"
                    : "HDR 模式：亮度由 macOS 原生实时控制"
            } else if anySupported {
                state.statusMessage = "DDC/CI 硬件通道已连接"
            } else {
                state.statusMessage = "显示器未响应 DDC/CI（请检查显示器菜单中的 DDC/CI 开关）"
            }

            DispatchQueue.main.async { completion(state) }
        }
    }

    public func writeVCP(display: DisplayInfo, vcp: VCPCode, value: UInt16, completion: ((Bool) -> Void)? = nil) {
        queue.async { [weak self] in
            let ok = self?.writeVCPSync(display: display, vcp: vcp, value: value) ?? false
            if let completion {
                DispatchQueue.main.async { completion(ok) }
            }
        }
    }
}
