import SwiftUI

/// A set of stops for Kumoro's cursor on a small stage: out of the orb, from spot to spot, and home again.
struct KumoroTour {
    struct Stop { var point: CGPoint; var at: Double }
    /// Where it comes from. The orb, unless it flies in from outside.
    var from: CGPoint
    var home: CGPoint
    var stops: [Stop]
    var back: Double
    var speed = 0.7

    func flight(_ t: Double) -> (flight: KumoroFlight, settled: Bool)? {
        guard let i = stops.lastIndex(where: { $0.at <= t }) else { return nil }
        if t >= back {
            let f = KumoroFlight(start: stops[i].point, end: home, began: back, returning: true, speed: speed)
            return f.progress(t) >= 1 ? nil : (f, false)
        }
        let start = i == 0 ? from : stops[i - 1].point
        let f = KumoroFlight(start: start, end: stops[i].point, began: stops[i].at, returning: false,
                              launchFraction: i == 0 && from == home ? 0 : 1, speed: speed)
        return (f, f.progress(t) >= 1)
    }

    /// How many stops it has pressed by now.
    func pressed(_ t: Double) -> Int { stops.filter { t >= $0.at + 0.75 }.count }
}
