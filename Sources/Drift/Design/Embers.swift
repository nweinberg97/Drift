import SwiftUI

/// The ember look: a fuse that burns along the progress line, a warmth that
/// builds in the last minute, and a frame that glows when time's up.
/// All of it can be turned off (Settings → Embers) and stays still with
/// Reduce Motion. Drawn with plain shapes on purpose (no Canvas), so the
/// snapshot runner on CI's Macs can render it.
enum Ember {
    static let deep = Color(red: 0.55, green: 0.16, blue: 0.04)
    static let cool = Color(red: 0.72, green: 0.30, blue: 0.12)
    static let ember = Color(red: 0.95, green: 0.47, blue: 0.20)
    static let hot = Color(red: 1.0, green: 0.72, blue: 0.42)
    static let white = Color(red: 1.0, green: 0.94, blue: 0.84)

    /// One glowing point: a pale centre, an orange body, a soft red halo.
    static func glow(_ size: CGFloat, opacity: Double = 1) -> some View {
        Circle()
            .fill(RadialGradient(colors: [white, hot, ember.opacity(0.55), .clear], center: .center, startRadius: 0, endRadius: size / 2))
            .frame(width: size, height: size)
            .opacity(opacity)
    }

    /// A steady pseudo-random number for spark `i`, so sparks don't jump around.
    static func seed(_ i: Int) -> Double {
        let x = sin(Double(i) * 12.9898 + 78.233) * 43_758.5453
        return x - x.rounded(.down)
    }
}

/// The progress line as a fuse: the spent part cools behind a hot tip that
/// throws a spark now and then. In the last minute, sparks lift off the whole
/// line, more and more as it runs out.
struct EmberFuse: View {
    let progress: Double
    let remaining: TimeInterval
    let running: Bool
    var height: CGFloat = 2.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, x = max(2, w * min(1, max(0, progress)))
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.control)
                Rectangle()
                    .fill(LinearGradient(colors: running ? [Ember.cool, Ember.ember, Ember.hot] : [Theme.tertiaryText, Theme.tertiaryText],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: x)
                if running {
                    if reduceMotion {
                        Ember.glow(9).position(x: x, y: height / 2)
                    } else {
                        TimelineView(.animation(minimumInterval: 1.0 / 30)) { tl in
                            sparks(t: tl.date.timeIntervalSinceReferenceDate, tip: x, width: w)
                        }
                    }
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func sparks(t: Double, tip: CGFloat, width: CGFloat) -> some View {
        let heat = remaining < 60 ? (60 - max(0, remaining)) / 60 : 0
        let flicker = 0.8 + 0.2 * sin(t * 13) * sin(t * 7.3)
        let count = 3 + Int(heat * 9)
        ZStack {
            Ember.glow(10 + 6 * heat, opacity: flicker).position(x: tip, y: height / 2)
            ForEach(0..<count, id: \.self) { i in
                let period = heat > 0 ? 1.6 - heat * 0.7 : 2.8
                let phase = (t / period + Ember.seed(i)).truncatingRemainder(dividingBy: 1)
                // Before the last minute every spark comes off the tip; after,
                // some lift from anywhere along the burnt line.
                let fromLine = heat > 0 && i % 2 == 1
                let x0 = fromLine ? CGFloat(Ember.seed(i + 40)) * tip : tip - CGFloat(Ember.seed(i + 7) * 6)
                let drift = CGFloat(sin(phase * 6 + Double(i)) * 2.5)
                Ember.glow(CGFloat(3.5 - 1.5 * phase), opacity: (1 - phase) * 0.9)
                    .position(x: x0 + drift, y: height / 2 - CGFloat(phase) * (14 + 10 * heat))
            }
        }
    }
}

/// The last minute: a warm glow rising from the bottom of the widget.
struct EmberWarmth: View {
    let remaining: TimeInterval
    let running: Bool

    var body: some View {
        let heat = running && remaining < 60 ? (60 - max(0, remaining)) / 60 : 0
        LinearGradient(colors: [Ember.ember.opacity(0.28 * heat), Ember.ember.opacity(0)], startPoint: .bottom, endPoint: .center)
            .allowsHitTesting(false)
            .animation(.easeInOut(duration: 1), value: heat)
            .accessibilityHidden(true)
    }
}

/// Time's up: the whole frame glows like the edge of a fire, with embers
/// lifting off its top. Without embers (or with Reduce Motion) it's a steady
/// warm edge.
struct EmberFrame: View {
    let active: Bool
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if active {
                if reduceMotion {
                    frame(t: 0)
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { tl in frame(t: tl.date.timeIntervalSinceReferenceDate) }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func frame(t: Double) -> some View {
        let flicker = 0.78 + 0.22 * sin(t * 3.1) * sin(t * 1.7)
        return GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(AngularGradient(colors: [Ember.hot, Ember.ember, Ember.deep, Ember.ember, Ember.hot, Ember.cool, Ember.hot],
                                                  center: .center, angle: .degrees(t * 35)), lineWidth: 2)
                    .shadow(color: Ember.ember.opacity(0.85 * flicker), radius: 9)
                    .opacity(flicker)
                ForEach(0..<12, id: \.self) { i in
                    let phase = (t / 1.8 + Ember.seed(i)).truncatingRemainder(dividingBy: 1)
                    let x = CGFloat(0.08 + 0.84 * Ember.seed(i + 20)) * geo.size.width + CGFloat(sin(phase * 5 + Double(i)) * 3)
                    Ember.glow(CGFloat(5 - 2 * phase), opacity: (1 - phase) * 0.95)
                        .position(x: x, y: -CGFloat(phase) * 22)
                }
            }
        }
    }
}
