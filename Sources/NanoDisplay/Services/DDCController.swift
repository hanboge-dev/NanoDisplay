import Foundation
import CoreGraphics
import IOKit
#if arch(x86_64)
import IOKit.i2c
import IOKit.graphics
#endif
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
    private var cachedInputSources: [CGDirectDisplayID: [DDCInputSource]] = [:]
    private var probedCapabilitiesDisplays: Set<CGDirectDisplayID> = []
    #if arch(x86_64)
    private var cachedIntelFramebuffers: [CGDirectDisplayID: io_service_t] = [:]
    #endif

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
        #if arch(x86_64)
        return true
        #else
        return avServiceReadI2C != nil && avServiceWriteI2C != nil && (avServiceCreateWithService != nil || avServiceCreate != nil)
        #endif
    }

    public func invalidateCache() {
        queue.async { [weak self] in
            self?.cachedServices.removeAll()
            self?.cachedInputSources.removeAll()
            self?.probedCapabilitiesDisplays.removeAll()
            #if arch(x86_64)
            if let fbs = self?.cachedIntelFramebuffers.values {
                for fb in fbs where fb != 0 {
                    IOObjectRelease(fb)
                }
            }
            self?.cachedIntelFramebuffers.removeAll()
            #endif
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

    /// Builds a DDC/CI Capabilities Request packet (`0xF3`) at the given byte offset.
    public static func makeCapabilitiesRequestPacket(offset: UInt16) -> [UInt8] {
        let high = UInt8((offset >> 8) & 0xFF)
        let low = UInt8(offset & 0xFF)
        var packet: [UInt8] = [0x83, 0xF3, high, low, 0x00]
        var checksum: UInt8 = 0x6E ^ 0x51
        for i in 0..<4 {
            checksum ^= packet[i]
        }
        packet[4] = checksum
        return packet
    }

    /// Extracts the real physical input sources advertised inside a monitor's MCCS 0xF3 Capabilities string
    /// (specifically `vcp(... 60(0F 11 12) ...)`). Pure and fuzz-safe on truncated/malformed input.
    public static func parseInputSources(fromCapabilitiesString raw: String) -> [DDCInputSource] {
        guard !raw.isEmpty else { return [] }
        let lower = raw.lowercased()
        guard let vcpRange = lower.range(of: "vcp(") else { return [] }

        // Extract balanced contents of `vcp(...)`
        var depth = 1
        var idx = vcpRange.upperBound
        var vcpContentEnd: String.Index?
        while idx < lower.endIndex {
            let ch = lower[idx]
            if ch == "(" {
                depth += 1
            } else if ch == ")" {
                depth -= 1
                if depth == 0 {
                    vcpContentEnd = idx
                    break
                }
            }
            idx = lower.index(after: idx)
        }

        let vcpBody = String(lower[vcpRange.upperBound..<(vcpContentEnd ?? lower.endIndex)])

        // Scan top-level tokens inside `vcp(...)` to find `60(...)` without matching nested params of other VCP codes
        var cursor = vcpBody.startIndex
        var tokenStart: String.Index?
        var nestedDepth = 0
        var rawInputCodes: String?

        while cursor < vcpBody.endIndex {
            let ch = vcpBody[cursor]
            if nestedDepth == 0 {
                if ch == "(" {
                    let token = tokenStart.map { String(vcpBody[$0..<cursor]).trimmingCharacters(in: .whitespaces) } ?? ""
                    tokenStart = nil
                    let paramStart = vcpBody.index(after: cursor)
                    nestedDepth = 1
                    cursor = paramStart
                    var paramEnd: String.Index?
                    while cursor < vcpBody.endIndex && nestedDepth > 0 {
                        let innerCh = vcpBody[cursor]
                        if innerCh == "(" {
                            nestedDepth += 1
                        } else if innerCh == ")" {
                            nestedDepth -= 1
                            if nestedDepth == 0 {
                                paramEnd = cursor
                                break
                            }
                        }
                        cursor = vcpBody.index(after: cursor)
                    }
                    if token == "60", let end = paramEnd {
                        rawInputCodes = String(vcpBody[paramStart..<end])
                        break
                    }
                    if cursor < vcpBody.endIndex {
                        cursor = vcpBody.index(after: cursor)
                    }
                    continue
                } else if ch.isWhitespace {
                    tokenStart = nil
                } else if tokenStart == nil {
                    tokenStart = cursor
                }
            }
            cursor = vcpBody.index(after: cursor)
        }

        guard let codesBlock = rawInputCodes else { return [] }
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;"))
        var seen = Set<UInt16>()
        var result: [DDCInputSource] = []
        for piece in codesBlock.components(separatedBy: separators) {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let code = UInt16(trimmed, radix: 16), code > 0, !seen.contains(code) else {
                continue
            }
            seen.insert(code)
            result.append(DDCInputSource(code: code, name: DDCInputSource.defaultName(for: code)))
        }
        return result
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

        // 2. ProductID-only match (for displays that report serial 0 in CoreGraphics or EDID)
        if matchedService == nil, display.productID != 0 {
            if let byPID = pool.first(where: { $0.productID == display.productID }) {
                matchedService = byPID.service
            }
        }

        // 3. ProductName match
        if matchedService == nil {
            if let byName = pool.first(where: { $0.productName?.caseInsensitiveCompare(display.name) == .orderedSame }) {
                matchedService = byName.service
            }
        }

        // 4. Single external proxy fallback (ONLY when there is a single external proxy!)
        if matchedService == nil, pool.count == 1 {
            matchedService = pool[0].service
        }

        if let svc = matchedService,
           let avRef = createWithService(kCFAllocatorDefault, svc)?.takeRetainedValue() {
            cachedServices[display.id] = avRef
            return avRef
        }

        // Only use generic IOAVServiceCreate fallback when <= 1 external proxy exists so
        // multi-monitor setups NEVER accidentally hijack another monitor's I2C bus.
        if pool.count <= 1,
           let fallback = avServiceCreate?(kCFAllocatorDefault)?.takeRetainedValue() {
            cachedServices[display.id] = fallback
            return fallback
        }

        return nil
    }

    /// Extracts the normalized Apple Silicon display pipeline token (e.g. "dispext0", "dispext1", "disp0")
    /// from an IORegistry path so `DCPAVServiceProxy` (`dcpextN` / `dispextN:...`) matches its sibling
    /// `IOMobileFramebufferShim` (`dispextN@...`) deterministically on M1–M4 multi-monitor Macs.
    public static func extractDisplayNodeToken(from ioRegistryPath: String) -> String? {
        let lower = ioRegistryPath.lowercased()
        // Prefer explicit `dispext<N>` token (appears in both `dispext0@28000000` and `dispext0:dcpav-service-epic:0`)
        if let range = lower.range(of: #"dispext[0-9]+"#, options: .regularExpression) {
            return String(lower[range])
        }
        // Fallback: `dcpext<N>` maps 1:1 to `dispext<N>`
        if let range = lower.range(of: #"dcpext[0-9]+"#, options: .regularExpression) {
            return String(lower[range]).replacingOccurrences(of: "dcpext", with: "dispext")
        }
        if let range = lower.range(of: #"disp[0-9]+"#, options: .regularExpression) {
            return String(lower[range])
        }
        return nil
    }

    private func discoverFramebufferDisplayAttributesByToken() -> [String: (productID: UInt32?, serialNumber: UInt32?, productName: String?)] {
        var map: [String: (productID: UInt32?, serialNumber: UInt32?, productName: String?)] = [:]
        for className in ["IOMobileFramebufferShim", "AppleCLCD2", "IOMobileFramebufferAP"] {
            var iterator: io_iterator_t = 0
            guard let matching = IOServiceMatching(className),
                  IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iterator) }

            var svc = IOIteratorNext(iterator)
            while svc != 0 {
                defer {
                    IOObjectRelease(svc)
                    svc = IOIteratorNext(iterator)
                }
                var pathBuf = [CChar](repeating: 0, count: 1024)
                guard IORegistryEntryGetPath(svc, kIOServicePlane, &pathBuf) == KERN_SUCCESS else { continue }
                let path = String(cString: pathBuf)
                guard let token = Self.extractDisplayNodeToken(from: path), map[token] == nil else { continue }

                let props = propertiesDictionary(for: svc)
                if let displayAttrs = props["DisplayAttributes"] as? [String: Any],
                   let productAttrs = displayAttrs["ProductAttributes"] as? [String: Any] {
                    let pid = (productAttrs["ProductID"] as? NSNumber)?.uint32Value
                    let serial = (productAttrs["SerialNumber"] as? NSNumber)?.uint32Value
                    let name = productAttrs["ProductName"] as? String
                    if pid != nil || name != nil {
                        map[token] = (pid, serial, name)
                    }
                }
            }
        }
        return map
    }

    private func discoverProxyCandidates() -> [ProxyCandidate] {
        let fbMap = discoverFramebufferDisplayAttributesByToken()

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

            var displayAttrs: (productID: UInt32?, serialNumber: UInt32?, productName: String?) = (nil, nil, nil)
            var pathBuf = [CChar](repeating: 0, count: 1024)
            if IORegistryEntryGetPath(service, kIOServicePlane, &pathBuf) == KERN_SUCCESS,
               let token = Self.extractDisplayNodeToken(from: String(cString: pathBuf)),
               let matched = fbMap[token] {
                displayAttrs = matched
            } else {
                displayAttrs = findNearbyDisplayAttributes(for: service)
            }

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
        #if arch(x86_64)
        return readVCPIntelSync(display: display, vcp: vcp, retries: retries)
        #else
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
        #endif
    }

    @discardableResult
    public func writeVCPSync(display: DisplayInfo, vcp: VCPCode, value: UInt16, retries: Int = 3) -> Bool {
        #if arch(x86_64)
        return writeVCPIntelSync(display: display, vcp: vcp, value: value, retries: retries)
        #else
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
        #endif
    }

    /// Reads the monitor's MCCS 0xF3 Capabilities string in 32-byte chunks (bounded to <= 24 chunks = 768 bytes)
    /// so NanoDisplay can discover the real physical input ports (`60(...)`) instead of showing hardcoded presets.
    private func readCapabilitiesSync(display: DisplayInfo) -> String? {
        #if arch(x86_64)
        return readCapabilitiesIntelSync(display: display)
        #else
        guard let writeI2C = avServiceWriteI2C, let readI2C = avServiceReadI2C else { return nil }
        guard let service = resolveAVService(for: display) else { return nil }

        var bytes: [UInt8] = []
        var offset: UInt16 = 0
        for _ in 0..<24 {
            var req = Self.makeCapabilitiesRequestPacket(offset: offset)
            var chunk: [UInt8]? = nil

            for attempt in 0..<3 {
                if attempt > 0 { usleep(35_000) }
                let wr = req.withUnsafeMutableBytes { buf -> IOReturn in
                    guard let base = buf.baseAddress else { return kIOReturnBadArgument }
                    return writeI2C(service, 0x37, 0x51, base, UInt32(buf.count))
                }
                if wr != kIOReturnSuccess { continue }
                usleep(50_000)

                var reply = [UInt8](repeating: 0, count: 40)
                let rr = reply.withUnsafeMutableBytes { buf -> IOReturn in
                    guard let base = buf.baseAddress else { return kIOReturnBadArgument }
                    return readI2C(service, 0x37, 0x00, base, UInt32(buf.count))
                }
                guard rr == kIOReturnSuccess, reply[0] == 0x6E, reply[2] == 0xE3 else { continue }
                let len = Int(reply[1] & 0x7F)
                guard len >= 3, 2 + len < reply.count else { break }
                let replyOffset = (UInt16(reply[3]) << 8) | UInt16(reply[4])
                guard replyOffset == offset else { continue }
                let payloadLen = len - 3
                if payloadLen == 0 {
                    return bytes.isEmpty ? nil : String(bytes: bytes, encoding: .ascii)
                }
                chunk = Array(reply[5..<(5 + payloadLen)])
                break
            }

            guard let c = chunk, !c.isEmpty else { break }
            bytes.append(contentsOf: c)
            offset += UInt16(c.count)
        }
        return bytes.isEmpty ? nil : String(bytes: bytes, encoding: .ascii)
        #endif
    }

    #if arch(x86_64)
    // MARK: - Intel Mac (x86_64) IOFramebuffer / IOI2CInterface DDC Backend (Beta)

    private func resolveIntelFramebuffer(for display: DisplayInfo) -> io_service_t {
        if let cached = cachedIntelFramebuffers[display.id], cached != 0 {
            return cached
        }
        guard !display.isBuiltin else { return 0 }

        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IODisplayConnect") else { return 0 }
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return 0
        }
        defer { IOObjectRelease(iterator) }

        var fallbackFB: io_service_t = 0
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            let info = IODisplayCreateInfoDictionary(service, IOOptionBits(kIODisplayOnlyPreferredName)).takeRetainedValue() as NSDictionary
            let vendor = (info[kDisplayVendorID as String] as? NSNumber)?.uint32Value ?? 0
            let product = (info[kDisplayProductID as String] as? NSNumber)?.uint32Value ?? 0
            let serial = (info[kDisplaySerialNumber as String] as? NSNumber)?.uint32Value ?? 0

            var fb: io_service_t = 0
            guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &fb) == KERN_SUCCESS, fb != 0 else {
                continue
            }

            if vendor == display.vendorID && product == display.productID && (serial == 0 || display.serialNumber == 0 || serial == display.serialNumber) {
                if fallbackFB != 0 { IOObjectRelease(fallbackFB) }
                cachedIntelFramebuffers[display.id] = fb
                return fb
            }
            if fallbackFB == 0 {
                fallbackFB = fb
            } else {
                IOObjectRelease(fb)
            }
        }

        if fallbackFB != 0 {
            cachedIntelFramebuffers[display.id] = fallbackFB
        }
        return fallbackFB
    }

    private func sendIntelI2CRequest(framebuffer: io_service_t, request: inout IOI2CRequest) -> Bool {
        var busCount: IOItemCount = 0
        guard IOFBGetI2CInterfaceCount(framebuffer, &busCount) == kIOReturnSuccess, busCount > 0 else {
            return false
        }
        for bus in 0..<busCount {
            var interface: io_service_t = 0
            guard IOFBCopyI2CInterfaceForBus(framebuffer, bus, &interface) == kIOReturnSuccess, interface != 0 else {
                continue
            }
            defer { IOObjectRelease(interface) }

            var connect: IOI2CConnectRef?
            guard IOI2CInterfaceOpen(interface, 0, &connect) == kIOReturnSuccess, let conn = connect else {
                continue
            }
            defer { IOI2CInterfaceClose(conn, 0) }

            let kr = IOI2CSendRequest(conn, 0, &request)
            if kr == kIOReturnSuccess && request.result == kIOReturnSuccess {
                return true
            }
        }
        return false
    }

    private func readVCPIntelSync(display: DisplayInfo, vcp: VCPCode, retries: Int) -> DDCReadResult? {
        let fb = resolveIntelFramebuffer(for: display)
        guard fb != 0 else { return nil }

        // Intel IOI2C write payload includes sub-address 0x51 followed by DDC body
        var sendData: [UInt8] = [0x51] + Self.makeReadRequestPacket(vcp: vcp.rawValue)
        var replyData = [UInt8](repeating: 0, count: 12)

        for attempt in 0..<retries {
            if attempt > 0 { usleep(30_000) }
            replyData = [UInt8](repeating: 0, count: 12)

            let ok = sendData.withUnsafeMutableBytes { sendBuf -> Bool in
                replyData.withUnsafeMutableBytes { replyBuf -> Bool in
                    guard let sPtr = sendBuf.baseAddress, let rPtr = replyBuf.baseAddress else { return false }
                    var req = IOI2CRequest()
                    req.commFlags = 0
                    req.sendAddress = 0x6E
                    req.sendTransactionType = IOOptionBits(kIOI2CSimpleTransactionType)
                    req.sendBuffer = vm_address_t(UInt(bitPattern: sPtr))
                    req.sendBytes = UInt32(sendBuf.count)
                    req.minReplyDelay = 40_000_000 // 40ms in nanoseconds
                    req.replyAddress = 0x6F
                    req.replySubAddress = 0x51
                    req.replyTransactionType = IOOptionBits(kIOI2CDDCciReplyTransactionType)
                    req.replyBuffer = vm_address_t(UInt(bitPattern: rPtr))
                    req.replyBytes = UInt32(replyBuf.count)
                    return sendIntelI2CRequest(framebuffer: fb, request: &req)
                }
            }
            if ok, let parsed = Self.parseReadReply(replyData, expectedVCP: vcp.rawValue) {
                return DDCReadResult(current: parsed.current, maximum: parsed.maximum, rawReply: replyData)
            }
        }
        return nil
    }

    private func writeVCPIntelSync(display: DisplayInfo, vcp: VCPCode, value: UInt16, retries: Int) -> Bool {
        let fb = resolveIntelFramebuffer(for: display)
        guard fb != 0 else { return false }

        var sendData: [UInt8] = [0x51] + Self.makeWritePacket(vcp: vcp.rawValue, value: value)
        for attempt in 0..<retries {
            if attempt > 0 { usleep(45_000) }
            let ok = sendData.withUnsafeMutableBytes { sendBuf -> Bool in
                guard let sPtr = sendBuf.baseAddress else { return false }
                var req = IOI2CRequest()
                req.commFlags = 0
                req.sendAddress = 0x6E
                req.sendTransactionType = IOOptionBits(kIOI2CSimpleTransactionType)
                req.sendBuffer = vm_address_t(UInt(bitPattern: sPtr))
                req.sendBytes = UInt32(sendBuf.count)
                req.replyTransactionType = IOOptionBits(kIOI2CNoTransactionType)
                return sendIntelI2CRequest(framebuffer: fb, request: &req)
            }
            if ok {
                usleep(45_000)
                return true
            }
        }
        return false
    }

    private func readCapabilitiesIntelSync(display: DisplayInfo) -> String? {
        let fb = resolveIntelFramebuffer(for: display)
        guard fb != 0 else { return nil }

        var bytes: [UInt8] = []
        var offset: UInt16 = 0
        for _ in 0..<24 {
            var sendData: [UInt8] = [0x51] + Self.makeCapabilitiesRequestPacket(offset: offset)
            var chunk: [UInt8]? = nil

            for attempt in 0..<3 {
                if attempt > 0 { usleep(35_000) }
                var replyData = [UInt8](repeating: 0, count: 40)
                let ok = sendData.withUnsafeMutableBytes { sendBuf -> Bool in
                    replyData.withUnsafeMutableBytes { replyBuf -> Bool in
                        guard let sPtr = sendBuf.baseAddress, let rPtr = replyBuf.baseAddress else { return false }
                        var req = IOI2CRequest()
                        req.commFlags = 0
                        req.sendAddress = 0x6E
                        req.sendTransactionType = IOOptionBits(kIOI2CSimpleTransactionType)
                        req.sendBuffer = vm_address_t(UInt(bitPattern: sPtr))
                        req.sendBytes = UInt32(sendBuf.count)
                        req.minReplyDelay = 50_000_000
                        req.replyAddress = 0x6F
                        req.replySubAddress = 0x51
                        req.replyTransactionType = IOOptionBits(kIOI2CDDCciReplyTransactionType)
                        req.replyBuffer = vm_address_t(UInt(bitPattern: rPtr))
                        req.replyBytes = UInt32(replyBuf.count)
                        return sendIntelI2CRequest(framebuffer: fb, request: &req)
                    }
                }
                guard ok, replyData[0] == 0x6E, replyData[2] == 0xE3 else { continue }
                let len = Int(replyData[1] & 0x7F)
                guard len >= 3, 2 + len < replyData.count else { break }
                let replyOffset = (UInt16(replyData[3]) << 8) | UInt16(replyData[4])
                guard replyOffset == offset else { continue }
                let payloadLen = len - 3
                if payloadLen == 0 {
                    return bytes.isEmpty ? nil : String(bytes: bytes, encoding: .ascii)
                }
                chunk = Array(replyData[5..<(5 + payloadLen)])
                break
            }

            guard let c = chunk, !c.isEmpty else { break }
            bytes.append(contentsOf: c)
            offset += UInt16(c.count)
        }
        return bytes.isEmpty ? nil : String(bytes: bytes, encoding: .ascii)
    }
    #endif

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

            #if arch(x86_64)
            let hasDDCChannel = self.resolveIntelFramebuffer(for: display) != 0
            #else
            let hasDDCChannel = self.isIOAVSupported && self.resolveAVService(for: display) != nil
            #endif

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
                if let cachedInputs = self.cachedInputSources[display.id] {
                    state.detectedInputSources = cachedInputs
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
                #if arch(x86_64)
                state.statusMessage = "DDC/CI 硬件通道已连接（Intel 实验性支持）"
                #else
                state.statusMessage = "DDC/CI 硬件通道已连接"
                #endif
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

    /// Asynchronously probes the monitor's MCCS 0xF3 Capabilities string once per connection to populate
    /// its true physical input ports without delaying initial brightness/volume reads.
    public func readSupportedInputSources(for display: DisplayInfo, completion: @escaping ([DDCInputSource]) -> Void) {
        guard !display.isBuiltin else {
            DispatchQueue.main.async { completion([]) }
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            if let cached = self.cachedInputSources[display.id] {
                DispatchQueue.main.async { completion(cached) }
                return
            }
            if self.probedCapabilitiesDisplays.contains(display.id) {
                DispatchQueue.main.async { completion([]) }
                return
            }
            self.probedCapabilitiesDisplays.insert(display.id)
            let raw = self.readCapabilitiesSync(display: display) ?? ""
            let parsed = Self.parseInputSources(fromCapabilitiesString: raw)
            if !parsed.isEmpty {
                self.cachedInputSources[display.id] = parsed
            }
            DispatchQueue.main.async { completion(parsed) }
        }
    }
}
