import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Heat and battery during a scan.
public struct DeviceConditions: Sendable, Equatable {
    public enum Thermal: Int, Sendable, Comparable {
        case nominal, fair, serious, critical
        public static func < (a: Thermal, b: Thermal) -> Bool { a.rawValue < b.rawValue }
    }

    public var thermal: Thermal
    /// 0 to 1, or nil when the device does not report a level.
    public var batteryLevel: Float?
    public var isCharging: Bool

    public init(thermal: Thermal, batteryLevel: Float?, isCharging: Bool) {
        self.thermal = thermal
        self.batteryLevel = batteryLevel
        self.isCharging = isCharging
    }

    /// What to tell the person scanning, or nil when nothing needs saying.
    public var warning: String? {
        if thermal == .critical { return "The phone is too hot. Finish the scan now." }
        if thermal == .serious { return "The phone is getting hot. Tracking may slow down." }
        if let batteryLevel, !isCharging, batteryLevel <= 0.1 { return "The battery is at \(Int((batteryLevel * 100).rounded())) percent. Finish soon." }
        return nil
    }

    /// True when a scan should stop taking new frames.
    public var shouldStop: Bool { thermal == .critical }

    public init(thermalState: ProcessInfo.ThermalState, batteryLevel: Float?, isCharging: Bool) {
        let thermal: Thermal
        switch thermalState {
        case .nominal: thermal = .nominal
        case .fair: thermal = .fair
        case .serious: thermal = .serious
        case .critical: thermal = .critical
        @unknown default: thermal = .fair
        }
        self.init(thermal: thermal, batteryLevel: batteryLevel, isCharging: isCharging)
    }
}

/// Reads the conditions of this device. Battery figures need UIKit and are nil elsewhere.
@MainActor
public final class DeviceConditionMonitor {
    public init() {
        #if canImport(UIKit) && !os(watchOS)
        UIDevice.current.isBatteryMonitoringEnabled = true
        #endif
    }

    public var current: DeviceConditions {
        #if canImport(UIKit) && !os(watchOS)
        let device = UIDevice.current
        let level = device.batteryLevel >= 0 ? device.batteryLevel : nil
        let charging = device.batteryState == .charging || device.batteryState == .full
        return DeviceConditions(thermalState: ProcessInfo.processInfo.thermalState, batteryLevel: level, isCharging: charging)
        #else
        return DeviceConditions(thermalState: ProcessInfo.processInfo.thermalState, batteryLevel: nil, isCharging: false)
        #endif
    }
}
