// The marks of a simulated device's status bar, drawn from the Simulator's on iOS 27 in each state of the battery and the signals.
import SwiftUI

extension DeviceStatus {
    /// The battery's color: green while it charges, red from 20% down, else the status bar's own.
    fileprivate func batteryColor(_ foreground: Color) -> Color {
        isCharging ? Color(.sRGB, red: 52 / 255, green: 199 / 255, blue: 89 / 255) : battery <= 0.2 ? Color(.sRGB, red: 1, green: 56 / 255, blue: 60 / 255) : foreground
    }
}

/// The charging bolt around `center`, `height` high; `outset` widens it on every side, for the gap that the battery leaves around it.
private struct ChargingBolt: Shape {
    var outset: CGFloat = 0

    private static let points = [CGPoint(x: 0.137, y: -0.449), CGPoint(x: 0.018, y: -0.059), CGPoint(x: 0.294, y: -0.05), CGPoint(x: -0.135, y: 0.47), CGPoint(x: -0.018, y: 0.076), CGPoint(x: -0.306, y: 0.056)]

    func path(in rect: CGRect) -> Path {
        let height = rect.height
        let bolt = Path { path in
            path.addLines(Self.points.map { CGPoint(x: rect.midX + $0.x * height, y: rect.midY + $0.y * height) })
            path.closeSubpath()
        }
        return bolt.union(bolt.strokedPath(StrokeStyle(lineWidth: height * 0.05 + outset * 2, lineJoin: .round)))
    }
}

/// A phone's battery, `width` wide with its cap: filled up to its level, the rest and the cap faint.
struct DeviceBatteryMark: View {
    let status: DeviceStatus
    let foreground: Color
    let width: CGFloat
    /// The height where it does not follow the width as a phone's does.
    var height: CGFloat?

    var body: some View {
        let unit = width / 29, color = status.batteryColor(foreground), body = CGSize(width: 26.33 * unit, height: height ?? 13.67 * unit)
        ZStack(alignment: .leading) {
            ZStack(alignment: .leading) {
                foreground.opacity(0.3)
                color.frame(width: body.width * status.battery)
            }
            .frame(width: body.width, height: body.height)
            .clipShape(RoundedRectangle(cornerRadius: 4.3 * unit, style: .continuous))
            UnevenRoundedRectangle(bottomTrailingRadius: 2.5 * unit, topTrailingRadius: 2.5 * unit, style: .circular)
                .fill(status.battery >= 1 ? color : foreground.opacity(0.3))
                .frame(width: 2 * unit, height: 5 * unit)
                .offset(x: 27 * unit)
            if status.isCharging {
                ChargingBolt(outset: 1.2 * unit).fill(.black).frame(width: body.width, height: 14.2 * unit).blendMode(.destinationOut)
                ChargingBolt().fill(foreground).frame(width: body.width, height: 14.2 * unit)
            }
        }
        .frame(width: width, height: body.height, alignment: .leading)
        .compositingGroup()
    }
}

/// The Wi-Fi mark with its bars, all of them faint without a connection.
struct DeviceWiFiMark: View {
    let bars: Int?
    let foreground: Color
    let size: CGFloat
    /// The folded Duo's faint bars are darker than a phone's.
    var faint = 0.25

    var body: some View {
        ZStack {
            Image(systemName: "wifi").opacity(faint)
            if let bars, bars > 0 {
                Image(systemName: "wifi").mask(alignment: .bottom) {
                    // The bars are arcs about the mark's lower end.
                    GeometryReader { proxy in
                        let reach = proxy.size.height * [0, 0.4, 0.66, 2][min(bars, 3)]
                        Circle().frame(width: reach * 2, height: reach * 2).position(x: proxy.size.width / 2, y: proxy.size.height * 0.96)
                    }
                }
            }
        }
        .font(.system(size: size, weight: .semibold))
        .foregroundStyle(foreground)
    }
}

/// A phone's cellular signal: four bars, or four faint dots without service, whose centers lie on the view's own. `size` is a dot's diameter.
struct DeviceSignalMark: View {
    let bars: Int?
    let foreground: Color
    let size: CGFloat

    private static let heights = [6.5, 8.6, 11.2, 13.6]

    var body: some View {
        let unit = size / 3.6
        HStack(alignment: .bottom, spacing: 2.07 * unit) {
            ForEach(0..<4, id: \.self) { index in
                Capsule().fill(foreground.opacity(index < bars ?? 0 ? 1 : 0.25)).frame(width: size, height: bars == nil ? size : Self.heights[index] * unit)
            }
        }
        .frame(height: size, alignment: .bottom)
    }
}

/// The folded iPhone Duo's status marks beside the page: the time, and under it the battery's ring around the Wi-Fi mark, open at the bottom over the four cellular dots. Places and sizes were measured on iOS 27.1, from the item's top center.
struct DeviceStatusColumn: View {
    let status: DeviceStatus
    let foreground: Color

    var body: some View {
        TimelineView(.everyMinute) { context in
            GeometryReader { proxy in
                let x = proxy.size.width / 2 + 0.4
                Text(status.time(context.date))
                    .font(.system(size: 16.5, weight: .semibold, design: .rounded))
                    .fixedSize()
                    .position(x: x, y: 13)
                DeviceStatusRing(status: status, foreground: foreground).position(x: x, y: 50.2)
            }
        }
        .foregroundStyle(foreground)
    }
}

/// The iPhone Duo's Wi-Fi inside the battery's ring, whose gap at the bottom holds the signal's dots, centered on the Wi-Fi.
struct DeviceStatusRing: View {
    let status: DeviceStatus
    let foreground: Color

    private static let center = CGPoint(x: 24, y: 24)
    private static let dots = [CGPoint(x: -9.9, y: 16.1), CGPoint(x: -3.5, y: 18.8), CGPoint(x: 3.5, y: 18.8), CGPoint(x: 9.9, y: 16.1)]

    var body: some View {
        ZStack {
            ZStack {
                ring(to: 1).foregroundStyle(foreground.opacity(0.25))
                ring(to: max(0.01, status.battery)).foregroundStyle(status.batteryColor(foreground))
                if status.isCharging {
                    Circle().frame(width: 10.4, height: 10.4).position(x: Self.center.x, y: 5.8).blendMode(.destinationOut)
                    ChargingBolt().frame(width: 10.4, height: 10.4).position(x: Self.center.x, y: 5.8)
                }
            }
            .compositingGroup()
            DeviceWiFiMark(bars: status.wifiBars, foreground: foreground, size: 16.3, faint: 0.3)
            ForEach(Array(Self.dots.enumerated()), id: \.offset) { index, dot in
                Circle().frame(width: 4, height: 4).position(x: Self.center.x + dot.x, y: Self.center.y + dot.y).opacity(index < status.cellularBars ?? 0 ? 1 : 0.25)
            }
        }
        .foregroundStyle(foreground)
        .frame(width: 48, height: 48)
    }

    private func ring(to level: Double) -> some View {
        Path { $0.addArc(center: Self.center, radius: 18.8, startAngle: .degrees(150), endAngle: .degrees(150 + 240 * level), clockwise: false) }
            .stroke(style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
    }
}
