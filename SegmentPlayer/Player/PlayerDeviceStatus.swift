import SwiftUI
import Combine
import UIKit

/// iPhone compact-height landscape has no normal system status bar. Use actual
/// clock and battery readings there, rather than drawing a fake status bar.
struct PlayerDeviceStatus: View {
    @State private var batteryLevel: Float = -1
    @State private var batteryState: UIDevice.BatteryState = .unknown
    @State private var wasMonitoring = false

    var body: some View {
        HStack(spacing: 8) {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                Text(context.date, style: .time)
                    .accessibilityLabel("时间")
                    .accessibilityValue(context.date.formatted(date: .omitted, time: .shortened))
            }
            if batteryLevel >= 0 {
                HStack(spacing: 3) {
                    Image(systemName: batterySymbol)
                    Text("\(Int((batteryLevel * 100).rounded()))%")
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("电量 \(Int((batteryLevel * 100).rounded()))%")
            }
        }
        .font(.caption.weight(.medium).monospacedDigit())
        .fixedSize()
        .onAppear {
            wasMonitoring = UIDevice.current.isBatteryMonitoringEnabled
            UIDevice.current.isBatteryMonitoringEnabled = true
            refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in refresh() }
        .onDisappear { UIDevice.current.isBatteryMonitoringEnabled = wasMonitoring }
    }

    private func refresh() {
        batteryLevel = UIDevice.current.batteryLevel
        batteryState = UIDevice.current.batteryState
    }
    private var batterySymbol: String {
        if batteryState == .charging { return "battery.100percent.bolt" }
        switch batteryLevel {
        case 0..<0.125: return "battery.0percent"
        case 0.125..<0.375: return "battery.25percent"
        case 0.375..<0.625: return "battery.50percent"
        case 0.625..<0.875: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}
