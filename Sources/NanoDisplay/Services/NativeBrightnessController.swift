import Foundation
import CoreGraphics
import AppKit
import Darwin

public final class NativeBrightnessController {
    public static let shared = NativeBrightnessController()

    private typealias CanChangeFunc = @convention(c) (CGDirectDisplayID) -> Bool
    private typealias GetBrightnessFunc = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFunc = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private typealias HDRBoolFunc = @convention(c) (CGDirectDisplayID) -> Bool
    private typealias HDRSetFunc = @convention(c) (CGDirectDisplayID, Bool) -> Void

    private var canChangeFn: CanChangeFunc?
    private var getBrightnessFn: GetBrightnessFunc?
    private var setBrightnessFn: SetBrightnessFunc?

    private var supportsHDRFn: HDRBoolFunc?
    private var isHDREnabledFn: HDRBoolFunc?
    private var setHDREnabledFn: HDRSetFunc?

    private init() {
        if let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY) {
            if let sym = dlsym(handle, "DisplayServicesCanChangeBrightness") {
                canChangeFn = unsafeBitCast(sym, to: CanChangeFunc.self)
            }
            if let sym = dlsym(handle, "DisplayServicesGetBrightness") {
                getBrightnessFn = unsafeBitCast(sym, to: GetBrightnessFunc.self)
            }
            if let sym = dlsym(handle, "DisplayServicesSetBrightness") {
                setBrightnessFn = unsafeBitCast(sym, to: SetBrightnessFunc.self)
            }
        }

        if let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) {
            if let sym = dlsym(sl, "SLSDisplaySupportsHDRMode") ?? dlsym(sl, "CoreDisplay_Display_SupportsHDRMode") {
                supportsHDRFn = unsafeBitCast(sym, to: HDRBoolFunc.self)
            }
            if let sym = dlsym(sl, "SLSDisplayIsHDRModeEnabled") ?? dlsym(sl, "CoreDisplay_Display_IsHDRModeEnabled") {
                isHDREnabledFn = unsafeBitCast(sym, to: HDRBoolFunc.self)
            }
            if let sym = dlsym(sl, "SLSDisplaySetHDRModeEnabled") ?? dlsym(sl, "CoreDisplay_Display_SetHDRModeEnabled") {
                setHDREnabledFn = unsafeBitCast(sym, to: HDRSetFunc.self)
            }
        }
    }

    // MARK: - Native Brightness

    public func canChangeBrightness(displayID: CGDirectDisplayID) -> Bool {
        canChangeFn?(displayID) ?? false
    }

    public func getBrightness(displayID: CGDirectDisplayID) -> Float? {
        guard let fn = getBrightnessFn else { return nil }
        var val: Float = 0
        let rc = fn(displayID, &val)
        guard rc == 0 else { return nil }
        return min(max(val, 0), 1)
    }

    @discardableResult
    public func setBrightness(displayID: CGDirectDisplayID, value: Float) -> Bool {
        guard let fn = setBrightnessFn else { return false }
        let clamped = min(max(value, 0), 1)
        return fn(displayID, clamped) == 0
    }

    // MARK: - Native HDR Control

    public func supportsHDR(displayID: CGDirectDisplayID) -> Bool {
        if let fn = supportsHDRFn {
            return fn(displayID)
        }
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               CGDirectDisplayID(num.uint32Value) == displayID {
                return screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.05
            }
        }
        return false
    }

    public func isHDRActive(displayID: CGDirectDisplayID) -> Bool {
        if let fn = isHDREnabledFn {
            return fn(displayID)
        }
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               CGDirectDisplayID(num.uint32Value) == displayID {
                return screen.maximumExtendedDynamicRangeColorComponentValue > 1.05
                    && screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.05
            }
        }
        return false
    }

    @discardableResult
    public func setHDREnabled(displayID: CGDirectDisplayID, enabled: Bool) -> Bool {
        guard let fn = setHDREnabledFn, supportsHDR(displayID: displayID) else { return false }
        fn(displayID, enabled)
        return true
    }
}
