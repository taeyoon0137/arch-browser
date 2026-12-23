// What a simulated device's status bar shows.
import Foundation

struct DeviceStatus: Equatable {
    /// 0 to 1.
    var battery = 1.0
    /// Whether the Mac takes power from its adapter, which the device shows as charging.
    var isCharging = false
    /// The Wi-Fi mark's bars, 0 to 3; nil without a connection.
    var wifiBars: Int? = 3
    /// The cellular signal's bars, 0 to 4; nil for no cellular service, which a Mac never has.
    var cellularBars: Int?

    func time(_ date: Date) -> String { Self.clock(date) }

    /// The hour and minute, as a device's status bar has them.
    static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "h:mm"
        return formatter.string(from: date)
    }

    /// The time as an iPad has it: with AM or PM in a 12-hour cycle.
    func padTime(_ date: Date) -> String { Self.string(date, template: "jmm") }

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
}
