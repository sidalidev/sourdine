import Foundation

/// Reads what came out of the driver when a tone went in, three times: allowed, muted, jammed.
public enum ChainVerdict {
    public struct Heard: Equatable, Sendable {
        /// How much of the tone is there: 0.1 when it all went through.
        public var tone: Double
        /// Everything, tone included.
        public var loudness: Double
        public var peak: Double

        public init(_ samples: [Float], tone frequency: Double, rate: Double = 48_000) {
            var sine = 0.0, cosine = 0.0, energy = 0.0, top = 0.0
            for (i, s) in samples.enumerated() {
                let x = Double(s), w = 2 * Double.pi * frequency * Double(i) / rate
                sine += x * sin(w)
                cosine += x * cos(w)
                energy += x * x
                top = max(top, abs(x))
            }
            let n = Double(max(samples.count, 1))
            tone = 2 * (sine * sine + cosine * cosine).squareRoot() / n
            loudness = (energy / n).squareRoot()
            peak = top
        }
    }

    /// nil when everything is as it should be, otherwise what is wrong.
    public static func problem(allowed: Heard, muted: Heard, jammed: Heard, level: Double) -> String? {
        if allowed.tone < level * 0.8 || allowed.tone > level * 1.2 { return "your voice wouldn't get through" }
        if muted.peak != 0 { return "a muted app would still hear something" }
        if jammed.loudness < 0.002 { return "a jammed app would hear silence" }
        if jammed.tone > level * 0.2 { return "a jammed app would still hear you" }
        return nil
    }
}
