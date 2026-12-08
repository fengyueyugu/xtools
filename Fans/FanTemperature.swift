import Foundation

struct FanTemperaturePoint: Codable, Equatable {
    let seconds: Double
    let celsius: Double
}

/// Measurements use the hottest valid CPU/GPU die sensor from the same board-specific set.
struct FanTemperatureReport: Codable, Equatable {
    let start: Double?
    let end: Double?
    let minimum: Double?
    let maximum: Double?
    let seconds: Double
    let samples: Int
    let missing: Int
    let trace: [FanTemperaturePoint]

    static func valid(_ value: Double) -> Bool { value.isFinite && (5...125).contains(value) }
    var isSane: Bool {
        guard seconds.isFinite, (0...86_400).contains(seconds), (0...200_000).contains(samples), (0...200_000).contains(missing),
              trace.count <= 48, samples >= trace.count,
              [start,end,minimum,maximum].compactMap({ $0 }).allSatisfy(Self.valid),
              trace.allSatisfy({ Self.valid($0.celsius) && $0.seconds.isFinite && (0...seconds).contains($0.seconds) })
        else { return false }
        if samples == 0 {
            return [start, end, minimum, maximum].allSatisfy { $0 == nil }
        }
        guard let minimum, let maximum, minimum <= maximum else { return false }
        let range = minimum...maximum
        guard [start,end].compactMap({ $0 }).allSatisfy(range.contains),
              trace.allSatisfy({ range.contains($0.celsius) }) else { return false }
        return zip(trace, trace.dropFirst()).allSatisfy { $0.seconds <= $1.seconds }
    }
    var difference: Double? {
        guard let start, let end, samples >= 2 else { return nil }
        return end - start
    }
    var changeDescription: String {
        guard let value = difference else { return "起止读数不足" }
        let tenth = (value * 10).rounded() / 10
        if tenth == 0 { return "持平（按 0.1 °C）" }
        return String(format: "%@ %.1f °C", tenth < 0 ? "下降" : "上升", abs(tenth))
    }

    static func extract(from output: inout String) -> Self? {
        guard let open = output.range(of: "[XTools:thermal]"),
              let close = output.range(of: "[/XTools:thermal]", range: open.upperBound..<output.endIndex)
        else { return nil }
        let bytes = Data(output[open.upperBound..<close.lowerBound].utf8)
        output.removeSubrange(open.lowerBound..<close.upperBound)
        guard bytes.count <= 8192, let report = try? JSONDecoder().decode(Self.self, from: bytes), report.isSane else { return nil }
        return report
    }
}
