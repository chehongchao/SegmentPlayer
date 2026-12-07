import Foundation

func timeString(_ seconds: Double, precise: Bool = true) -> String {
    guard seconds.isFinite, seconds >= 0, seconds < 360000000 else { return "00:00:00" }
    let total = Int((seconds * 1000).rounded())
    let main = String(format: "%02d:%02d:%02d", total / 3600000, total / 60000 % 60, total / 1000 % 60)
    return precise ? main + String(format: ".%03d", total % 1000) : main
}

func parseTime(_ string: String) -> Double? {
    let parts = string.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
    guard (1...3).contains(parts.count) else { return nil }
    var result: Double = 0
    for (index, part) in parts.enumerated() {
        guard let value = Double(part), value.isFinite, value >= 0 else { return nil }
        if index > 0 && value >= 60 { return nil }
        if index < parts.count - 1 && value.rounded(.down) != value { return nil }
        result = result * 60 + value
    }
    return result.isFinite && result < 360000000 ? result : nil
}

struct AppFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
