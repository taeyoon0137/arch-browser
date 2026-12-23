// What a simulated device's status bar shows: this Mac's time, battery and network, or the fixed values of a screenshot (`DeviceSimulationSettings.showsScreenshotStatus`).
import Combine
import CoreWLAN
import Foundation
import IOKit.ps
import Network

struct DeviceStatus: Equatable {
    /// 0 to 1.
    var battery = 1.0
    /// Whether the Mac takes power from its adapter, which the device shows as charging.
    var isCharging = false
    /// The Wi-Fi mark's bars, 0 to 3; nil without a connection.
    var wifiBars: Int? = 3
    /// The cellular signal's bars, 0 to 4; nil for no cellular service, which a Mac never has.
    var cellularBars: Int?
    /// The time to show in place of the Mac's.
    var fixedTime: String?

    /// The values that device makers' own screenshots show: 9:41, a full battery off the charger, and full signals.
    static let screenshot = DeviceStatus(cellularBars: 4, fixedTime: "9:41")

    func time(_ date: Date) -> String { fixedTime ?? Self.clock(date) }

    /// The hour and minute in the Mac's own 12- or 24-hour cycle, without AM or PM, as a device's status bar has it.
    static func clock(_ date: Date, locale: Locale = .autoupdatingCurrent) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        // The hour's own symbol tells the cycle: some 12-hour locales have no "a", and French writes a literal "h".
        let is24Hour = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale)?.contains { $0 == "H" || $0 == "k" } ?? false
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = is24Hour ? "HH:mm" : "h:mm"
        return formatter.string(from: date)
    }

    /// The time as an iPad has it: with AM or PM in a 12-hour cycle.
    func padTime(_ date: Date) -> String { Self.string(fixedTime == nil ? date : Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: date) ?? date, template: "jmm") }

    /// The weekday and date as an iPad has them, such as "Wed Dec 23" and "12월 23일 수요일".
    static func day(_ date: Date, locale: Locale = .autoupdatingCurrent) -> String {
        let isKorean = locale.language.languageCode == .korean
        return string(date, template: isKorean ? "MMMdEEEE" : "MMMdEEE", locale: locale).replacingOccurrences(of: ",", with: "")
    }

    private static func string(_ date: Date, template: String, locale: Locale = .autoupdatingCurrent) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }

    /// The bars for a Wi-Fi signal's strength in dBm.
    static func bars(rssi: Int) -> Int { rssi >= -60 ? 3 : rssi >= -72 ? 2 : 1 }
}

/// This Mac's status: the battery and the network as the system reports a change, and the Wi-Fi signal's strength, which it reports to no one, as a preview that shows it asks (`follow`).
@MainActor final class MacStatus: ObservableObject {
    static let shared = MacStatus()
    @Published private(set) var status = DeviceStatus()
    private let monitor = NWPathMonitor()
    private var path: NWPath?

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            MainActor.assumeIsolated { self?.path = path; self?.read() }
        }
        monitor.start(queue: .main)
        if let source = IOPSNotificationCreateRunLoopSource({ _ in MainActor.assumeIsolated { MacStatus.shared.read() } }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        read()
    }

    /// Reads the status every 30 seconds until the task is cancelled.
    func follow() async {
        while !Task.isCancelled {
            read()
            try? await Task.sleep(for: .seconds(30), tolerance: .seconds(5))
        }
    }

    private func read() {
        var next = DeviceStatus()
        if let battery = Self.battery() { (next.battery, next.isCharging) = battery }
        if let path {
            if path.status != .satisfied {
                next.wifiBars = nil
            } else if path.usesInterfaceType(.wifi), let rssi = CWWiFiClient.shared().interface()?.rssiValue(), rssi != 0 {
                next.wifiBars = DeviceStatus.bars(rssi: rssi)
            }
        }
        if next != status { status = next }
    }

    /// The internal battery's level and whether the adapter powers the Mac; nil for a Mac without a battery, which the device shows as full.
    private static func battery() -> (Double, Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let values = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any], values[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let level = values[kIOPSCurrentCapacityKey] as? Int, let full = values[kIOPSMaxCapacityKey] as? Int, full > 0 else { continue }
            return (min(1, max(0, Double(level) / Double(full))), values[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return nil
    }
}
