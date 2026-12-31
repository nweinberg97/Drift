import AppKit
import DriftCore
import SwiftUI

/// The moving picture on a break card: a figure to follow for stretches and
/// workouts, a walker for walks, a breathing circle, or the drink or snack
/// going down sip by sip and bite by bite. Drawn in a 100 x 130 box with Core
/// Graphics, so it needs no graphics hardware.
struct BreakPicture: NSViewRepresentable {
    let exercise: BreakExercise
    let color: Color
    /// Seconds into the break at a given moment.
    let elapsed: (Date) -> Double

    func makeNSView(context: Context) -> BreakPictureView { BreakPictureView() }

    func updateNSView(_ view: BreakPictureView, context: Context) {
        view.exercise = exercise
        view.color = color
        view.elapsed = elapsed
        view.needsDisplay = true
    }
}

final class BreakPictureView: NSView {
    var exercise: BreakExercise?
    var color: Color = .orange
    var elapsed: (Date) -> Double = { _ in 0 }
    private var tick: Timer?

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        tick?.invalidate()
        tick = nil
        guard window != nil else { return }
        let interval = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 1.0 / 30
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.needsDisplay = true }
        }
        // .common, so it keeps moving inside an open menu too.
        RunLoop.main.add(timer, forMode: .common)
        tick = timer
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let exercise, !exercise.steps.isEmpty, let cg = NSGraphicsContext.current?.cgContext else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let t = max(0, self.elapsed(Date()))
            // A little headroom, so raised hands and jumps aren't cut off.
            let k = min(self.bounds.width / 108, self.bounds.height / 146)
            // Keep scenery (trees, doorways, a tilted glass) inside the frame.
            cg.saveGState()
            cg.clip(to: self.bounds)
            defer { cg.restoreGState() }
            var pen = Pen(cg: cg)
            pen.translateBy(x: (self.bounds.width - 100 * k) / 2, y: (self.bounds.height - 130 * k) / 2)
            pen.scaleBy(x: k, y: k)
            BreakDraw(exercise: exercise, color: self.color, t: t).draw(in: pen)
        }
    }
}

/// What to paint with: a colour, or a top-to-bottom gradient.
enum Ink {
    case color(Color)
    case linearGradient(Gradient, startPoint: CGPoint, endPoint: CGPoint)
}

/// A small drawing context over Core Graphics. Copies keep their own
/// transform and clip, like SwiftUI's GraphicsContext.
struct Pen {
    let cg: CGContext
    private var transform = CGAffineTransform.identity
    private var clips: [(CGPath, Bool)] = []

    init(cg: CGContext) { self.cg = cg }

    mutating func translateBy(x: CGFloat, y: CGFloat) { transform = transform.translatedBy(x: x, y: y) }
    mutating func scaleBy(x: CGFloat, y: CGFloat) { transform = transform.scaledBy(x: x, y: y) }
    mutating func rotate(by angle: Angle) { transform = transform.rotated(by: CGFloat(angle.radians)) }

    mutating func clip(to path: Path, style: FillStyle = FillStyle()) {
        clips.append((path.applying(transform).cgPath, style.isEOFilled))
    }

    private func drawing(_ body: () -> Void) {
        cg.saveGState()
        for (path, evenOdd) in clips {
            cg.addPath(path)
            cg.clip(using: evenOdd ? .evenOdd : .winding)
        }
        cg.concatenate(transform)
        body()
        cg.restoreGState()
    }

    private static func cgColor(_ c: Color) -> CGColor { NSColor(c).cgColor }

    private static func cgGradient(_ g: Gradient) -> CGGradient? {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                   colors: g.stops.map { cgColor($0.color) } as CFArray,
                   locations: g.stops.map(\.location))
    }

    /// Starts and ends a layer, so `cut` only erases what's drawn inside it.
    func beginLayer() { cg.beginTransparencyLayer(auxiliaryInfo: nil) }
    func endLayer() { cg.endTransparencyLayer() }

    /// Erases a band along `path`: a thin gap that separates a limb from the
    /// body behind it, so an arm across the chest still reads.
    func cut(_ path: Path, lineWidth: CGFloat) {
        drawing {
            cg.setBlendMode(.clear)
            cg.setLineWidth(lineWidth)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.addPath(path.cgPath)
            cg.strokePath()
        }
    }

    func fill(_ path: Path, with ink: Ink) {
        drawing {
            cg.addPath(path.cgPath)
            switch ink {
            case let .color(c):
                cg.setFillColor(Self.cgColor(c))
                cg.fillPath()
            case let .linearGradient(g, start, end):
                cg.clip()
                if let grad = Self.cgGradient(g) {
                    cg.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
            }
        }
    }

    func stroke(_ path: Path, with ink: Ink, style: StrokeStyle) {
        drawing {
            cg.setLineWidth(style.lineWidth)
            cg.setLineCap(style.lineCap)
            cg.setLineJoin(style.lineJoin)
            if !style.dash.isEmpty { cg.setLineDash(phase: style.dashPhase, lengths: style.dash) }
            cg.addPath(path.cgPath)
            switch ink {
            case let .color(c):
                cg.setStrokeColor(Self.cgColor(c))
                cg.strokePath()
            case let .linearGradient(g, start, end):
                cg.replacePathWithStrokedPath()
                cg.clip()
                if let grad = Self.cgGradient(g) {
                    cg.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
            }
        }
    }

    func stroke(_ path: Path, with ink: Ink, lineWidth: CGFloat) {
        stroke(path, with: ink, style: StrokeStyle(lineWidth: lineWidth))
    }

    /// Centred text, like a caption under the picture.
    func text(_ string: String, at point: CGPoint, color: Color, size: CGFloat) {
        drawing {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
            let text = NSAttributedString(string: string, attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: .semibold),
                .foregroundColor: NSColor(color),
            ])
            let sz = text.size()
            text.draw(at: CGPoint(x: point.x - sz.width / 2, y: point.y - sz.height / 2))
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

/// The cue on screen at a moment: "Twist left".
func breakCue(_ exercise: BreakExercise, at t: Double) -> BreakExercise.Step? {
    guard !exercise.steps.isEmpty else { return nil }
    return exercise.steps[exercise.position(at: t).index]
}

private struct BreakDraw {
    let exercise: BreakExercise
    let color: Color
    let t: Double

    private var pos: (index: Int, into: Double) { exercise.position(at: t) }
    private var step: BreakExercise.Step { exercise.steps[pos.index] }
    private var cue: BreakCue { step.cue }
    private var into: Double { pos.into }

    func draw(in ctx: Pen) {
        if exercise.kind == .breathe { return breath(ctx) }
        switch exercise.viz {
        case "walk": walker(ctx, scene: exercise.scene ?? "out", pace: exercise.pace)
        case "stairs": walker(ctx, scene: "stairs", pace: 1)
        case "eyes": eyes(ctx)
        case "glass": glass(ctx)
        case "mug": mug(ctx)
        case "bottle": bottle(ctx)
        case "apple": apple(ctx)
        case "banana": banana(ctx)
        case "berries": berries(ctx)
        case "orange": orange(ctx)
        case "nuts": nuts(ctx)
        case "carrots": carrots(ctx)
        case "yogurt": yogurt(ctx)
        case "egg": egg(ctx)
        case "edamame": edamame(ctx)
        case "chocolate": chocolate(ctx)
        case "cucumber": cucumber(ctx)
        case "ricecake": ricecake(ctx)
        default: figure(ctx)
        }
    }

    // MARK: Helpers

    private static func ease(_ f: Double) -> CGFloat { CGFloat(-(cos(Double.pi * f) - 1) / 2) }
    private static func rad(_ deg: Double) -> Double { deg * Double.pi / 180 }

    private func line(_ ctx: Pen, _ a: CGPoint, _ b: CGPoint, _ w: CGFloat, _ opacity: Double = 1) {
        var p = Path()
        p.move(to: a)
        p.addLine(to: b)
        ctx.stroke(p, with: .color(color.opacity(opacity)), style: StrokeStyle(lineWidth: w, lineCap: .round))
    }

    /// The breath, in embers. One warm core. Breathing in, the core swells
    /// and a sphere of embers flows out of it together, slowly turning, its
    /// glow widening; breathing out, everything settles back into a small
    /// core. The embers move as one, each only a touch ahead or behind.
    private static let ball: [(x: Double, y: Double, z: Double, lag: Double, size: Double, ph: Double)] = (0..<380).map { i in
        let u = Ember.seed(i * 7 + 1), z = Ember.seed(i * 13 + 5) * 2 - 1, phi = Ember.seed(i * 29 + 11) * 2 * Double.pi
        let rr = cbrt(0.02 + 0.98 * u), q = sqrt(max(0, 1 - z * z))
        return (rr * q * cos(phi), rr * q * sin(phi), rr * z, 0.88 + 0.24 * Ember.seed(i * 31 + 7),
                0.55 + 0.75 * pow(Ember.seed(i * 41 + 3), 1.6), Ember.seed(i * 53 + 17) * 2 * Double.pi)
    }

    private func emberBall(_ ctx: Pen, _ c: CGPoint, _ s: Double) {
        let radius = 37.0, pulse = 0.96 + 0.04 * sin(t * 1.1), th = t * 0.14
        // Fully out, it is still a small glowing ball, never a dot.
        let core = (8 + 11 * s) * pulse, rest = 0.38
        let glow = 24 + 24 * s
        for i in 0..<16 {   // the sphere's glow widens with it, in fine steps so it has no rings
            dot(ctx, c, CGFloat(glow * (1 - Double(i) * 0.058)), Color(red: 1, green: 0.55, blue: 0.25).opacity(0.01 + 0.012 * s))
        }
        var pts: [(z: Double, at: CGPoint, r: Double, o: Double)] = []
        for b in Self.ball {
            let p = rest + (1 - rest) * pow(s, b.lag)
            let x = b.x * cos(th) + b.z * sin(th), z = -b.x * sin(th) + b.z * cos(th), dep = (z + 1) / 2
            let d = core * 0.6 + (radius - core * 0.6) * p, wob = 0.7 * p
            let at = CGPoint(x: c.x + CGFloat(x * d + sin(t * 0.4 + b.ph) * wob), y: c.y + CGFloat(b.y * d + cos(t * 0.33 + b.ph * 1.3) * wob))
            let o = (0.25 + 0.6 * dep) * (0.88 + 0.12 * sin(t * 0.6 + b.ph * 2))
            pts.append((z, at, b.size * (0.75 + 0.45 * dep), o))
        }
        for q in pts.sorted(by: { $0.z < $1.z }) {
            // warm, soft embers: a dim red edge and an orange heart, never a white sparkle
            dot(ctx, q.at, CGFloat(q.r * 1.3), Color(red: 0.82, green: 0.32, blue: 0.1).opacity(0.35 * q.o))
            dot(ctx, q.at, CGFloat(q.r * 0.85), Color(red: 0.96, green: 0.54, blue: 0.24).opacity(0.8 * q.o))
            dot(ctx, q.at, CGFloat(q.r * 0.4), Color(red: 1, green: 0.76, blue: 0.48).opacity(q.o))
        }
        for i in 0..<14 {   // the core's halo, growing and brightening with the core
            dot(ctx, c, CGFloat(core * 3 * (1 - Double(i) * 0.065)), Color(red: 1, green: 0.58, blue: 0.27).opacity(0.035 + 0.015 * s))
        }
        dot(ctx, c, CGFloat(core), Color(red: 0.97, green: 0.58, blue: 0.31))
        dot(ctx, c, CGFloat(core * 0.7), Color(red: 1, green: 0.85, blue: 0.65))
        dot(ctx, c, CGFloat(core * 0.38), Color(red: 1, green: 0.98, blue: 0.94))
    }

    private func dot(_ ctx: Pen, _ c: CGPoint, _ r: CGFloat, _ fill: Color) {
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(fill))
    }

    /// "1 bite left", "3 bites left".
    private func countLeft(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many) left" }

    private func label(_ ctx: Pen, _ text: String, y: CGFloat = 122) {
        ctx.text(text, at: CGPoint(x: 50, y: y), color: color, size: 10.5)
    }

    /// How many of a pose have happened so far (bites taken, sips sipped).
    private func count(_ pose: String, partWay: Bool = true) -> Int {
        let done = exercise.steps.prefix(pos.index).filter { $0.cue.pose == pose }.count
        return done + (partWay && cue.pose == pose && into > cue.secs * 0.4 ? 1 : 0)
    }

    private func total(_ pose: String) -> Int { exercise.steps.filter { $0.cue.pose == pose }.count }

    /// Points around an arc, for wedges and peel.
    private func arc(_ c: CGPoint, _ r: CGFloat, from a: Double, to b: Double, steps n: Int = 12) -> [CGPoint] {
        (0...n).map { i in
            let ang = a + (b - a) * Double(i) / Double(n)
            return CGPoint(x: c.x + r * CGFloat(cos(ang)), y: c.y + r * CGFloat(sin(ang)))
        }
    }

    /// Draws `shape`, then punches out bite marks.
    private func bitten(_ ctx: Pen, bites: Int, spots: [(CGFloat, CGFloat, CGFloat)], _ shape: (Pen) -> Void) {
        var l = ctx
        for (x, y, r) in spots.prefix(bites) {
            var hole = Path(CGRect(x: -50, y: -50, width: 200, height: 230))
            hole.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            l.clip(to: hole, style: FillStyle(eoFill: true))
        }
        shape(l)
    }

    // MARK: Figure

    /// The wall, desk or chair a side-view move uses, drawn behind the figure.
    private func props(_ ctx: Pen) {
        guard let scene = exercise.scene else { return }
        let ink = Ink.color(color.opacity(0.32))
        let line = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
        func stroke(_ points: [CGPoint]) {
            var path = Path()
            path.addLines(points)
            ctx.stroke(path, with: ink, style: line)
        }
        switch scene {
        case "wall":
            stroke([CGPoint(x: 92, y: 6), CGPoint(x: 92, y: 127)])
        case "wallBehind":
            stroke([CGPoint(x: 28, y: 6), CGPoint(x: 28, y: 127)])
        case "desk":
            ctx.fill(Path(roundedRect: CGRect(x: 76, y: 82, width: 26, height: 5), cornerRadius: 1.5), with: ink)
            stroke([CGPoint(x: 97, y: 87), CGPoint(x: 97, y: 127)])
        case "chair":
            stroke([CGPoint(x: 24, y: 56), CGPoint(x: 26, y: 90), CGPoint(x: 45, y: 90)])
            stroke([CGPoint(x: 27, y: 90), CGPoint(x: 27, y: 127)])
            stroke([CGPoint(x: 43, y: 90), CGPoint(x: 44, y: 127)])
        default:
            return
        }
        stroke([CGPoint(x: 6, y: 127.5), CGPoint(x: 100, y: 127.5)])
    }

    private func figure(_ ctx: Pen) {
        let poses = Pose.poses
        var from = pos.index > 0 ? (poses[exercise.steps[pos.index - 1].cue.pose] ?? .stand) : .stand
        var to = poses[cue.pose] ?? .stand
        var f = Self.ease(min(1, into / min(1.3, cue.secs * 0.7)))
        if let alt = cue.alt {
            let second = Int(into) % 2 == 1
            from = poses[second ? cue.pose : alt] ?? .stand
            to = poses[second ? alt : cue.pose] ?? .stand
            f = Self.ease(into.truncatingRemainder(dividingBy: 1))
        }
        let p = from.mix(to, f)
        let shade = Ink.linearGradient(
            Gradient(stops: [.init(color: color, location: 0), .init(color: color.opacity(0.72), location: 1)]),
            startPoint: CGPoint(x: 0, y: 8), endPoint: CGPoint(x: 0, y: 128))
        props(ctx)
        ctx.beginLayer()
        defer { ctx.endLayer() }
        func limb(_ a: Pt, _ b: Pt, _ c: Pt, _ w: CGFloat, _ o: Double, gap: Bool = false) {
            var path = Path()
            path.move(to: a.cg)
            path.addLine(to: b.cg)
            path.addLine(to: c.cg)
            if gap { ctx.cut(path, lineWidth: w + 4) }
            let tinted = Ink.linearGradient(
                Gradient(stops: [.init(color: color.opacity(o), location: 0), .init(color: color.opacity(0.72 * o), location: 1)]),
                startPoint: CGPoint(x: 0, y: 8), endPoint: CGPoint(x: 0, y: 128))
            ctx.stroke(path, with: tinted, style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
        }
        let feetY = max(p.fl.y, p.fr.y)
        ctx.fill(Path(ellipseIn: CGRect(x: (p.fl.x + p.fr.x) / 2 - 22, y: min(128, feetY + 3) - 2.6, width: 44, height: 5.2)),
                 with: .color(color.opacity(0.16)))
        limb(p.hipl, p.kl, p.fl, 8, 0.6)
        limb(p.sl, p.el, p.hl, 6.5, 0.6)
        let s1 = p.sl.mix(p.sr, 0.14), s2 = p.sl.mix(p.sr, 0.86), h1 = p.hipl.mix(p.hipr, 0.1), h2 = p.hipl.mix(p.hipr, 0.9)
        var torso = Path()
        torso.move(to: s1.cg)
        torso.addLine(to: s2.cg)
        torso.addLine(to: h2.cg)
        torso.addLine(to: h1.cg)
        torso.closeSubpath()
        ctx.fill(torso, with: shade)
        ctx.stroke(torso, with: shade, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
        var neck = Path()
        neck.move(to: p.neck.cg)
        neck.addLine(to: p.sl.mix(p.sr, 0.5).cg)
        ctx.stroke(neck, with: shade, style: StrokeStyle(lineWidth: 6, lineCap: .round))
        limb(p.hipr, p.kr, p.fr, 8, 1, gap: true)
        limb(p.sr, p.er, p.hr, 6.5, 1, gap: true)
        dot(ctx, p.head.cg, 9.5, color)
    }

    // MARK: Walker

    private func walker(_ base: Pen, scene: String, pace: Double) {
        let hall = scene == "hall", seg = 8.0
        let back = hall && Int(t / seg) % 2 == 1
        let turning = hall && t.truncatingRemainder(dividingBy: seg) > seg - 0.6
        let tt = t * pace
        let ph = tt * Double.pi * 2 / 1.1
        let hipY = 70 + 1.6 * abs(sin(ph))
        let hip = CGPoint(x: 50, y: hipY), sh = CGPoint(x: 50, y: hipY - 36), head = CGPoint(x: 52, y: hipY - 50)
        func leg(_ s: Double) -> (CGPoint, CGPoint) {
            let a = Self.rad(26 * sin(ph + s))
            let k = CGPoint(x: hip.x + 27 * CGFloat(sin(a)), y: hip.y + 27 * CGFloat(cos(a)))
            let b = a - Self.rad(max(0, 32 * sin(ph + s - 1.2)))
            return (k, CGPoint(x: k.x + 27 * CGFloat(sin(b)), y: k.y + 27 * CGFloat(cos(b))))
        }
        func arm(_ s: Double) -> (CGPoint, CGPoint) {
            let a = Self.rad(-22 * sin(ph + s))
            let e = CGPoint(x: sh.x + 17 * CGFloat(sin(a)), y: sh.y + 17 * CGFloat(cos(a)))
            let b = a + Self.rad(25)
            return (e, CGPoint(x: e.x + 16 * CGFloat(sin(b)), y: e.y + 16 * CGFloat(cos(b))))
        }
        var ctx = base
        if back {
            ctx.translateBy(x: 100, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }
        let shift = CGFloat((tt * 30).truncatingRemainder(dividingBy: 20))
        let far = CGFloat((tt * 10).truncatingRemainder(dividingBy: 60))
        let faint = StrokeStyle(lineWidth: 2.5, lineCap: .round)
        if scene == "stairs" {
            for i in 0..<7 {
                let x0 = -10 + CGFloat(i) * 20 - shift, y0 = 130 - CGFloat(i) * 10 + shift / 2
                var p = Path()
                p.move(to: CGPoint(x: x0, y: y0))
                p.addLine(to: CGPoint(x: x0 + 20, y: y0))
                p.addLine(to: CGPoint(x: x0 + 20, y: y0 - 10))
                ctx.stroke(p, with: .color(color.opacity(0.45)), style: faint)
            }
        } else {
            if scene == "sun" {
                dot(ctx, CGPoint(x: 84, y: 16), 7, color.opacity(0.55))
                for k in 0..<8 {
                    let a = Double(k) * Double.pi / 4
                    line(ctx, CGPoint(x: 84 + 10 * CGFloat(cos(a)), y: 16 + 10 * CGFloat(sin(a))),
                         CGPoint(x: 84 + 13 * CGFloat(cos(a)), y: 16 + 13 * CGFloat(sin(a))), 2, 0.5)
                }
            }
            if scene == "out" || scene == "sun" {
                for i in 0..<3 {
                    let x = CGFloat(i) * 60 - far + 10
                    line(ctx, CGPoint(x: x, y: 122), CGPoint(x: x, y: 98), 3, 0.22)
                    dot(ctx, CGPoint(x: x, y: 88), 13, color.opacity(0.16))
                }
            }
            if scene == "in" {
                for i in 0..<3 {
                    let x = CGFloat(i) * 60 - far + 6
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: 124))
                    p.addLine(to: CGPoint(x: x, y: 40))
                    p.addLine(to: CGPoint(x: x + 24, y: 40))
                    p.addLine(to: CGPoint(x: x + 24, y: 124))
                    ctx.stroke(p, with: .color(color.opacity(0.2)), style: faint)
                }
            }
            if hall {
                line(ctx, CGPoint(x: 4, y: 124), CGPoint(x: 4, y: 30), 3, 0.3)
                line(ctx, CGPoint(x: 96, y: 124), CGPoint(x: 96, y: 30), 3, 0.3)
            }
            for i in 0..<7 {
                let x = CGFloat(i) * 20 - shift
                line(ctx, CGPoint(x: x, y: 126), CGPoint(x: x + 10, y: 126), 2.5, 0.45)
            }
        }
        let fade = turning ? 0.5 : 1.0
        let (k1, f1) = leg(0), (k2, f2) = leg(Double.pi), (e1, h1) = arm(0), (e2, h2) = arm(Double.pi)
        line(ctx, hip, k2, 7.6, 0.55 * fade); line(ctx, k2, f2, 7.6, 0.55 * fade)
        line(ctx, sh, e2, 6.6, 0.55 * fade); line(ctx, e2, h2, 6.6, 0.55 * fade)
        line(ctx, sh, hip, 7.6, fade); line(ctx, hip, k1, 7.6, fade); line(ctx, k1, f1, 7.6, fade)
        line(ctx, sh, e1, 6.6, fade); line(ctx, e1, h1, 6.6, fade)
        dot(ctx, head, 9.5, color.opacity(fade))
    }

    // MARK: Breathing

    private func breath(_ ctx: Pen) {
        let f = min(1, into / max(0.1, cue.secs)), k = cue.pose
        let e = Double(Self.ease(f))
        var s = 0.0
        switch k {
        case "in", "inL", "inR": s = e
        case "inP": s = 0.75 * e
        case "in2": s = 0.75 + 0.25 * e
        case "out", "outL", "outR", "hum": s = 1 - e
        case "hold", "holdN": s = 1
        default: s = 0
        }
        let r = CGFloat(14 + 30 * s), c = CGPoint(x: 50, y: 56)
        if k == "hum" {
            for j in 0..<3 {
                let o = CGFloat((t * 30 + Double(j) * 10).truncatingRemainder(dividingBy: 30))
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r - 4 - o, y: c.y - r - 4 - o, width: (r + 4 + o) * 2, height: (r + 4 + o) * 2)),
                           with: .color(color.opacity(Double(0.55 * (1 - o / 30)))), lineWidth: 2)
            }
        }
        emberBall(ctx, c, s)
        if ["inL", "inR", "outL", "outR", "holdN"].contains(k) {
            let side = k.hasSuffix("L") ? "L" : k.hasSuffix("R") ? "R" : ""
            var nose = Path()
            nose.move(to: CGPoint(x: 36, y: 116))
            nose.addQuadCurve(to: CGPoint(x: 64, y: 116), control: CGPoint(x: 50, y: 102))
            ctx.stroke(nose, with: .color(color.opacity(0.5)), lineWidth: 2.5)
            dot(ctx, CGPoint(x: 43, y: 118), 4, color.opacity(side == "L" ? 1 : 0.2))
            dot(ctx, CGPoint(x: 57, y: 118), 4, color.opacity(side == "R" ? 1 : 0.2))
        }
    }

    // MARK: Eyes

    private func eyes(_ ctx: Pen) {
        let blink = cue.pose == "stand" ? max(0, sin(into * Double.pi * 1.2)) : 0
        let lid = CGFloat(14 * (1 - blink * 0.95))
        ctx.stroke(Path(roundedRect: CGRect(x: 14, y: 10, width: 72, height: 50), cornerRadius: 4), with: .color(color.opacity(0.5)), lineWidth: 2.5)
        line(ctx, CGPoint(x: 50, y: 10), CGPoint(x: 50, y: 60), 2, 0.5)
        var hills = Path()
        hills.move(to: CGPoint(x: 16, y: 50))
        for (x, y) in [(34, 34), (46, 44), (62, 26), (84, 48), (84, 58), (16, 58)] as [(CGFloat, CGFloat)] { hills.addLine(to: CGPoint(x: x, y: y)) }
        hills.closeSubpath()
        ctx.fill(hills, with: .color(color.opacity(0.35)))
        dot(ctx, CGPoint(x: 72, y: 22), 4, color.opacity(0.7))
        var eye = Path()
        eye.move(to: CGPoint(x: 22, y: 95))
        eye.addQuadCurve(to: CGPoint(x: 78, y: 95), control: CGPoint(x: 50, y: 95 - lid * 2))
        eye.addQuadCurve(to: CGPoint(x: 22, y: 95), control: CGPoint(x: 50, y: 95 + lid * 2))
        ctx.stroke(eye, with: .color(color), style: StrokeStyle(lineWidth: 3, lineJoin: .round))
        if lid > 3 { dot(ctx, CGPoint(x: 52 + 3 * CGFloat(sin(t)), y: 92), min(8, lid * 0.6), color) }
        label(ctx, "20 ft away")
    }

    // MARK: Drinks

    private static let tints: [String: (Color, Double)] = [
        "water": (Color(red: 0.557, green: 0.765, blue: 0.918), 0.7), "sparkling": (Color(red: 0.75, green: 0.89, blue: 0.97), 0.6),
        "lemon": (Color(red: 0.953, green: 0.894, blue: 0.541), 0.55), "cucumber": (Color(red: 0.663, green: 0.863, blue: 0.69), 0.55),
        "coconut": (Color(red: 0.937, green: 0.906, blue: 0.839), 0.75), "mint": (Color(red: 0.624, green: 0.847, blue: 0.659), 0.8),
        "chamomile": (Color(red: 0.945, green: 0.804, blue: 0.447), 0.85), "green": (Color(red: 0.725, green: 0.812, blue: 0.478), 0.85),
        "ginger": (Color(red: 0.941, green: 0.769, blue: 0.549), 0.8),
        "electrolyte": (Color(red: 0.965, green: 0.651, blue: 0.627), 0.62),
    ]

    private func glass(_ ctx: Pen) {
        let (tc, to) = Self.tints[exercise.tint ?? "water"] ?? Self.tints["water"]!
        let n = max(1, total("sip")), sips = count("sip", partWay: false), per = 1 / Double(n)
        var level = cue.pose == "fill" ? min(1, into / (cue.secs * 0.8)) : 1 - Double(sips) * per
        var tilt = 0.0
        if cue.pose == "sip" {
            let f = min(1, into / cue.secs)
            tilt = -32 * sin(f * Double.pi)
            level -= per * min(1, f * 1.3)
        }
        level = max(0, level)
        let top: CGFloat = 24, bot: CGFloat = 112, h = (bot - top) * CGFloat(level)
        var shape = Path()
        shape.move(to: CGPoint(x: 28, y: top))
        shape.addLine(to: CGPoint(x: 72, y: top))
        shape.addLine(to: CGPoint(x: 66, y: bot))
        shape.addLine(to: CGPoint(x: 34, y: bot))
        shape.closeSubpath()
        var g = ctx
        g.translateBy(x: 50, y: bot)
        g.rotate(by: .degrees(tilt))
        g.translateBy(x: -50, y: -bot)
        do {
            var l = g
            l.clip(to: shape)
            l.fill(Path(CGRect(x: 20, y: bot - h, width: 60, height: h + 2)), with: .color(tc.opacity(to)))
            if level > 0.05 {
                let bubbles = exercise.tint == "sparkling" ? 7 : 3
                for k in 0..<bubbles {
                    let y = bot - 6 - CGFloat((t * Double(14 + k * 3) + Double(k * 11)).truncatingRemainder(dividingBy: Double(max(4, h - 6))))
                    dot(l, CGPoint(x: 36 + CGFloat((k * 7) % 28), y: y), exercise.tint == "sparkling" ? 1.4 : 1.8, .white.opacity(0.7))
                }
            }
            if level > 0.1, exercise.tint == "lemon" {
                let y = max(top + 10, bot - h + 8)
                dot(l, CGPoint(x: 58, y: y), 9, Color(red: 0.953, green: 0.894, blue: 0.541))
            }
            if level > 0.1, exercise.tint == "cucumber" {
                let y = max(top + 12, bot - h + 12)
                dot(l, CGPoint(x: 44, y: y), 7, Color(red: 0.81, green: 0.925, blue: 0.81))
            }
        }
        g.stroke(shape, with: .color(color), style: StrokeStyle(lineWidth: 3, lineJoin: .round))
        // Electrolytes: a stick pack tips its powder in while the glass fills.
        if exercise.tint == "electrolyte", cue.pose == "fill" {
            var p = ctx
            p.translateBy(x: 76, y: 12)
            p.rotate(by: .degrees(-35))
            p.fill(Path(roundedRect: CGRect(x: -5, y: -14, width: 10, height: 28), cornerRadius: 2), with: .color(color))
            for k in 0..<4 {
                let f = (t * 1.6 + Double(k) * 0.25).truncatingRemainder(dividingBy: 1)
                dot(ctx, CGPoint(x: 66 - CGFloat(f) * 10, y: 22 + CGFloat(f) * 30), 1.6, color.opacity(0.8 * (1 - f)))
            }
        }
        let left = max(0, n - sips)
        label(ctx, "\(left) \(left == 1 ? "sip" : "sips") left", y: 124)
    }

    private func mug(_ ctx: Pen) {
        let (tc, _) = Self.tints[exercise.tint ?? "mint"] ?? Self.tints["mint"]!
        let n = max(1, total("sip")), sips = count("sip", partWay: false)
        let steeping = cue.pose == "steep", f = steeping ? min(1, into / cue.secs) : 1
        var level = 1 - Double(sips) / Double(n)
        if cue.pose == "sip" { level -= min(1, into / cue.secs) / Double(n) }
        let top: CGFloat = 50, bot: CGFloat = 110, h = (bot - top - 4) * CGFloat(max(0, level))
        for k in 0..<3 {
            let o = CGFloat((t * 12 + Double(k) * 9).truncatingRemainder(dividingBy: 26))
            let x = 38 + CGFloat(k) * 12, y = 44 - o
            var p = Path()
            p.move(to: CGPoint(x: x, y: y))
            p.addQuadCurve(to: CGPoint(x: x, y: y - 12), control: CGPoint(x: x - 5, y: y - 6))
            p.addQuadCurve(to: CGPoint(x: x, y: y - 24), control: CGPoint(x: x + 5, y: y - 18))
            ctx.stroke(p, with: .color(color.opacity(Double(0.7 * (1 - o / 26)))), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
        let body = Path(roundedRect: CGRect(x: 24, y: top, width: 48, height: bot - top), cornerRadius: 7)
        do {
            var l = ctx
            l.clip(to: body)
            l.fill(Path(CGRect(x: 20, y: bot - h, width: 56, height: h + 2)), with: .color(tc.opacity(0.25 + 0.6 * f)))
        }
        if steeping {
            line(ctx, CGPoint(x: 52, y: top - 14), CGPoint(x: 52, y: top + 26), 1.5)
            ctx.fill(Path(roundedRect: CGRect(x: 45, y: top + 24, width: 14, height: 16), cornerRadius: 2), with: .color(color.opacity(0.8)))
            ctx.fill(Path(roundedRect: CGRect(x: 47, y: top - 18, width: 10, height: 6), cornerRadius: 1), with: .color(color))
        }
        ctx.stroke(body, with: .color(color), lineWidth: 3)
        var handle = Path()
        handle.move(to: CGPoint(x: 72, y: top + 12))
        handle.addQuadCurve(to: CGPoint(x: 88, y: top + 28), control: CGPoint(x: 88, y: top + 12))
        handle.addQuadCurve(to: CGPoint(x: 72, y: top + 44), control: CGPoint(x: 88, y: top + 44))
        ctx.stroke(handle, with: .color(color), lineWidth: 3)
        label(ctx, steeping ? "Steeping…" : countLeft(max(0, n - sips), "sip", "sips"), y: 124)
    }

    private func bottle(_ ctx: Pen) {
        if cue.pose == "walk" { return walker(ctx, scene: "in", pace: 1) }
        let fills = count("fill", partWay: false)
        let level = CGFloat(min(1, (Double(fills) + min(1, into / cue.secs)) / Double(max(1, total("fill")))))
        let top: CGFloat = 36, bot: CGFloat = 116, h = (bot - top) * level
        var shape = Path()
        shape.move(to: CGPoint(x: 36, y: top))
        shape.addQuadCurve(to: CGPoint(x: 44, y: 26), control: CGPoint(x: 36, y: 28))
        shape.addLine(to: CGPoint(x: 44, y: 16))
        shape.addLine(to: CGPoint(x: 56, y: 16))
        shape.addLine(to: CGPoint(x: 56, y: 26))
        shape.addQuadCurve(to: CGPoint(x: 64, y: top), control: CGPoint(x: 64, y: 28))
        shape.addLine(to: CGPoint(x: 64, y: bot - 6))
        shape.addQuadCurve(to: CGPoint(x: 58, y: bot), control: CGPoint(x: 64, y: bot))
        shape.addLine(to: CGPoint(x: 42, y: bot))
        shape.addQuadCurve(to: CGPoint(x: 36, y: bot - 6), control: CGPoint(x: 36, y: bot))
        shape.closeSubpath()
        do {
            var l = ctx
            l.clip(to: shape)
            l.fill(Path(CGRect(x: 30, y: bot - h, width: 40, height: h + 2)), with: .color(color.opacity(0.75)))
        }
        ctx.stroke(shape, with: .color(color), style: StrokeStyle(lineWidth: 3, lineJoin: .round))
        ctx.fill(Path(roundedRect: CGRect(x: 42, y: 9, width: 16, height: 7), cornerRadius: 2), with: .color(color))
        if level < 1 {
            var stream = Path()
            stream.move(to: CGPoint(x: 50, y: 2))
            stream.addLine(to: CGPoint(x: 50, y: bot - h))
            ctx.stroke(stream, with: .color(color.opacity(0.6)), style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
        }
    }

    // MARK: Snacks

    /// Snacks are drawn in their own colours, so a banana looks like a banana.
    private enum Food {
        static func rgb(_ r: Int, _ g: Int, _ b: Int) -> Color {
            Color(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
        }
        static let appleRed = rgb(200, 49, 47), appleShade = rgb(160, 34, 38)
        static let stem = rgb(110, 76, 48), leaf = rgb(96, 160, 64)
        static let banana = rgb(244, 208, 63), bananaShade = rgb(222, 172, 34), bananaTip = rgb(92, 64, 36), bananaFlesh = rgb(250, 240, 200)
        static let blueberry = rgb(62, 76, 140), raspberry = rgb(206, 48, 70), berryLight = rgb(140, 150, 200)
        static let bowl = rgb(247, 244, 239), bowlRim = rgb(150, 160, 172)
        static let orange = rgb(242, 140, 40), orangeDeep = rgb(226, 112, 24), pith = rgb(252, 226, 190)
        static let nut = rgb(164, 106, 58), nutDark = rgb(132, 82, 44)
        static let carrot = rgb(238, 122, 34), carrotTip = rgb(246, 160, 80)
        static let hummus = rgb(233, 220, 192), hummusTop = rgb(214, 190, 140), dish = rgb(170, 160, 146)
        static let cup = rgb(142, 154, 166), spoon = rgb(167, 173, 180), yogurt = rgb(250, 248, 244)
        static let eggWhite = rgb(250, 248, 242), eggEdge = rgb(205, 200, 190), yolk = rgb(244, 182, 58)
        static let pod = rgb(112, 168, 62), bean = rgb(156, 204, 92)
        static let chocolate = rgb(98, 62, 42), chocolateDark = rgb(74, 46, 32)
        static let rind = rgb(72, 136, 58), flesh = rgb(220, 240, 200), seed = rgb(176, 214, 150)
        static let rice = rgb(234, 214, 170), peanut = rgb(186, 124, 62)
        static let shadow = Color.black.opacity(0.08)
    }

    private func apple(_ ctx: Pen) {
        let spots: [(CGFloat, CGFloat, CGFloat)] = [(74, 62, 13), (28, 70, 13), (70, 92, 13), (32, 96, 13), (52, 112, 13), (50, 40, 13), (80, 78, 13), (22, 84, 13)]
        let chew = cue.pose == "chew" ? 1 + 0.03 * CGFloat(sin(t * 9)) : 1
        var body = Path()
        body.move(to: CGPoint(x: 50, y: 46))
        body.addCurve(to: CGPoint(x: 18, y: 66), control1: CGPoint(x: 40, y: 36), control2: CGPoint(x: 18, y: 40))
        body.addCurve(to: CGPoint(x: 50, y: 108), control1: CGPoint(x: 18, y: 92), control2: CGPoint(x: 36, y: 114))
        body.addCurve(to: CGPoint(x: 82, y: 66), control1: CGPoint(x: 64, y: 114), control2: CGPoint(x: 82, y: 92))
        body.addCurve(to: CGPoint(x: 50, y: 46), control1: CGPoint(x: 82, y: 40), control2: CGPoint(x: 60, y: 36))
        body.closeSubpath()
        bitten(ctx, bites: count("bite"), spots: spots) { l in
            var g = l
            g.translateBy(x: 50, y: 76)
            g.scaleBy(x: chew, y: chew)
            g.translateBy(x: -50, y: -76)
            g.fill(body, with: .color(Food.appleRed))
            // A darker side and a shine, so it reads as round.
            g.fill(Path(ellipseIn: CGRect(x: 56, y: 56, width: 24, height: 46)), with: .color(Food.appleShade.opacity(0.45)))
            g.fill(Path(ellipseIn: CGRect(x: 28, y: 56, width: 9, height: 18)), with: .color(.white.opacity(0.35)))
        }
        var stem = Path()
        stem.move(to: CGPoint(x: 50, y: 46))
        stem.addCurve(to: CGPoint(x: 56, y: 26), control1: CGPoint(x: 50, y: 38), control2: CGPoint(x: 52, y: 30))
        ctx.stroke(stem, with: .color(Food.stem), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        var leaf = Path()
        leaf.move(to: CGPoint(x: 55, y: 32))
        leaf.addCurve(to: CGPoint(x: 74, y: 28), control1: CGPoint(x: 62, y: 24), control2: CGPoint(x: 72, y: 26))
        leaf.addCurve(to: CGPoint(x: 55, y: 32), control1: CGPoint(x: 68, y: 34), control2: CGPoint(x: 60, y: 36))
        ctx.fill(leaf, with: .color(Food.leaf))
    }

    private func banana(_ ctx: Pen) {
        let n = max(1, total("bite")), b = count("bite"), cut = CGFloat(min(1, Double(b) / Double(n)))
        // Peeled from the stem end, the way people do, down to here; eaten
        // from that end too, held by the peel that's left.
        let peeling = cue.pose == "peel"
        let f = peeling ? CGFloat(min(1, into / cue.secs)) : 1
        let peelX = 86 - 48 * f
        // A thick crescent: the tip on the left, the stem on the right.
        var body = Path()
        body.move(to: CGPoint(x: 14, y: 56))
        body.addCurve(to: CGPoint(x: 82, y: 46), control1: CGPoint(x: 22, y: 104), control2: CGPoint(x: 74, y: 102))
        body.addCurve(to: CGPoint(x: 14, y: 56), control1: CGPoint(x: 70, y: 76), control2: CGPoint(x: 32, y: 82))
        body.closeSubpath()
        var underside = Path()
        underside.move(to: CGPoint(x: 18, y: 64))
        underside.addCurve(to: CGPoint(x: 80, y: 52), control1: CGPoint(x: 28, y: 100), control2: CGPoint(x: 72, y: 98))
        var shine = Path()
        shine.move(to: CGPoint(x: 26, y: 66))
        shine.addCurve(to: CGPoint(x: 70, y: 60), control1: CGPoint(x: 38, y: 80), control2: CGPoint(x: 58, y: 78))
        // The fruit: pale, a little thinner than the peel, bitten from the stem end.
        let eatenTo = 88 - cut * (88 - peelX)
        do {
            var l = ctx
            l.clip(to: Path(CGRect(x: peelX - 2, y: 0, width: max(0, eatenTo - (peelX - 2)), height: 130)))
            var fruit = l
            fruit.translateBy(x: 48, y: 76)
            fruit.scaleBy(x: 0.97, y: 0.86)
            fruit.translateBy(x: -48, y: -76)
            fruit.fill(body, with: .color(Food.bananaFlesh))
        }
        // The peel still on, from the tip up to where it's peeled.
        do {
            var l = ctx
            l.clip(to: Path(CGRect(x: 0, y: 0, width: peelX, height: 130)))
            l.fill(body, with: .color(Food.banana))
            l.stroke(underside, with: .color(Food.bananaShade), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            l.stroke(shine, with: .color(.white.opacity(0.45)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            l.stroke(body, with: .color(Food.bananaShade), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
        dot(ctx, CGPoint(x: 14, y: 56), 3, Food.bananaTip)
        if f < 0.02 {
            var stem = Path()
            stem.move(to: CGPoint(x: 81, y: 48))
            stem.addLine(to: CGPoint(x: 88, y: 34))
            ctx.stroke(stem, with: .color(Food.stem), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            dot(ctx, CGPoint(x: 88, y: 34), 3, Food.bananaTip)
        } else {
            // Peel strips folded down from where it's peeled to.
            let drop = 10 + 24 * f
            for (k, dx) in [CGFloat(6), -2, -9].enumerated() {
                var strip = Path()
                let top = CGPoint(x: peelX + dx * 0.3, y: k == 0 ? 62 : (k == 1 ? 72 : 82))
                strip.move(to: top)
                strip.addQuadCurve(to: CGPoint(x: peelX + dx + 6, y: top.y + drop),
                                   control: CGPoint(x: peelX + dx * 1.6 + 8, y: top.y + drop * 0.45))
                ctx.stroke(strip, with: .color(k == 1 ? Food.bananaShade : Food.banana),
                           style: StrokeStyle(lineWidth: 6, lineCap: .round))
            }
        }
        if peeling { return label(ctx, "Peeling…") }
        label(ctx, countLeft(n - b, "bite", "bites"))
    }

    private func berries(_ ctx: Pen) {
        let spots: [(CGFloat, CGFloat)] = [(38, 82), (50, 78), (62, 82), (44, 88), (56, 88), (32, 90), (68, 90), (50, 70), (40, 74), (60, 74), (50, 90), (44, 96), (56, 96), (38, 96), (62, 96), (50, 64), (44, 66), (56, 66)]
        var bowl = Path()
        bowl.move(to: CGPoint(x: 18, y: 90))
        bowl.addQuadCurve(to: CGPoint(x: 82, y: 90), control: CGPoint(x: 50, y: 128))
        bowl.closeSubpath()
        let left = max(0, spots.count - count("bite") * 2)
        for (k, s) in spots.prefix(left).enumerated() {
            let c = CGPoint(x: s.0, y: s.1)
            if k % 3 == 1 {
                dot(ctx, c, 5.5, Food.raspberry)
                dot(ctx, CGPoint(x: c.x - 1.5, y: c.y - 1.5), 1.4, .white.opacity(0.5))
            } else {
                dot(ctx, c, 5.5, Food.blueberry)
                dot(ctx, CGPoint(x: c.x, y: c.y - 2.5), 1.3, Food.berryLight)
            }
        }
        ctx.fill(bowl, with: .color(Food.bowl))
        ctx.stroke(bowl, with: .color(Food.bowlRim), style: StrokeStyle(lineWidth: 3, lineJoin: .round))
    }

    private func orange(_ ctx: Pen) {
        let c = CGPoint(x: 50, y: 68)
        if cue.pose == "peel" {
            let f = min(1, into / cue.secs)
            dot(ctx, c, 34, Food.orange)
            // The peel comes away, showing the pale fruit under it.
            dot(ctx, c, 30, Food.pith.opacity(Double(f) * 0.9))
            var peel = Path()
            peel.addLines(arc(c, 34, from: -Double.pi / 2, to: -Double.pi / 2 + f * 2 * Double.pi, steps: 24))
            ctx.stroke(peel, with: .color(Food.orangeDeep), style: StrokeStyle(lineWidth: 6, lineCap: .round))
            dot(ctx, CGPoint(x: 50, y: 35), 3, Food.leaf)
            return label(ctx, "Peeling…")
        }
        let n = 10, left = max(0, n - count("bite"))
        for k in 0..<left {
            let a = Double(k) / Double(n) * Double.pi * 2 - Double.pi / 2
            var p = Path()
            p.move(to: c)
            p.addLines([c] + arc(c, 34, from: a, to: a + Double.pi * 2 / Double(n) - 0.08, steps: 6))
            p.closeSubpath()
            ctx.fill(p, with: .color(k % 2 == 0 ? Food.orange : Food.orangeDeep))
            ctx.stroke(p, with: .color(Food.pith), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
        label(ctx, countLeft(left, "segment", "segments"))
    }

    private func nuts(_ ctx: Pen) {
        let pile: [(CGFloat, CGFloat)] = [(50, 96), (38, 100), (62, 100), (44, 88), (56, 88), (30, 106), (70, 106), (50, 78), (40, 110), (60, 110)]
        ctx.fill(Path(ellipseIn: CGRect(x: 10, y: 106, width: 80, height: 16)), with: .color(Food.shadow))
        let left = max(0, pile.count - count("bite"))
        for (k, s) in pile.prefix(left).enumerated() {
            var g = ctx
            g.translateBy(x: s.0, y: s.1)
            g.rotate(by: .degrees(Double((k * 37) % 70 - 35)))
            // An almond: pointed at one end, with a lighter ridge.
            var almond = Path()
            almond.move(to: CGPoint(x: -9, y: 0))
            almond.addQuadCurve(to: CGPoint(x: 8, y: 0), control: CGPoint(x: 0, y: -11))
            almond.addQuadCurve(to: CGPoint(x: -9, y: 0), control: CGPoint(x: 0, y: 11))
            g.fill(almond, with: .color(k % 2 == 0 ? Food.nut : Food.nutDark))
            var ridge = Path()
            ridge.move(to: CGPoint(x: -5, y: -1))
            ridge.addLine(to: CGPoint(x: 4, y: -1))
            g.stroke(ridge, with: .color(.white.opacity(0.25)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
        label(ctx, "\(left) left", y: 40)
    }

    private func carrots(_ ctx: Pen) {
        let left = max(0, total("bite") - count("bite"))
        ctx.fill(Path(ellipseIn: CGRect(x: 44, y: 86, width: 44, height: 20)), with: .color(Food.hummus))
        ctx.stroke(Path(ellipseIn: CGRect(x: 44, y: 86, width: 44, height: 20)), with: .color(Food.dish), lineWidth: 2.5)
        ctx.fill(Path(ellipseIn: CGRect(x: 51, y: 89, width: 30, height: 10)), with: .color(Food.hummusTop))
        for k in 0..<left {
            let x = CGFloat(k) * 7, lift = CGFloat(k % 2) * 6
            var p = Path()
            p.move(to: CGPoint(x: 16 + x, y: 106))
            p.addLine(to: CGPoint(x: 26 + x, y: 46 + lift))
            p.addLine(to: CGPoint(x: 30 + x, y: 48 + lift))
            p.addLine(to: CGPoint(x: 22 + x, y: 108))
            p.closeSubpath()
            ctx.fill(p, with: .color(Food.carrot))
            var tip = Path()
            tip.move(to: CGPoint(x: 25 + x, y: 52 + lift))
            tip.addLine(to: CGPoint(x: 30 + x, y: 48 + lift))
            ctx.stroke(tip, with: .color(Food.carrotTip), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        label(ctx, "\(left) left")
    }

    private func yogurt(_ ctx: Pen) {
        let n = max(1, total("bite")), b = count("bite")
        let top: CGFloat = 50, bot: CGFloat = 108, h = (bot - top - 6) * CGFloat(1 - Double(b) / Double(n))
        var cup = Path()
        cup.move(to: CGPoint(x: 26, y: top))
        cup.addLine(to: CGPoint(x: 74, y: top))
        cup.addLine(to: CGPoint(x: 68, y: bot))
        cup.addLine(to: CGPoint(x: 32, y: bot))
        cup.closeSubpath()
        do {
            var l = ctx
            l.clip(to: cup)
            l.fill(Path(CGRect(x: 20, y: top, width: 60, height: bot - top)), with: .color(.white.opacity(0.5)))
            l.fill(Path(CGRect(x: 20, y: bot - h, width: 60, height: h)), with: .color(Food.yogurt))
            if h > 8 {
                // A few blueberries on top.
                for k in 0..<3 { dot(l, CGPoint(x: 40 + CGFloat(k) * 10, y: bot - h + 3), 3.2, Food.blueberry) }
            }
        }
        ctx.stroke(cup, with: .color(Food.cup), style: StrokeStyle(lineWidth: 3, lineJoin: .round))
        let biting = cue.pose == "bite"
        var g = ctx
        g.translateBy(x: 70, y: 40)
        g.rotate(by: .degrees(biting ? -10 : 20))
        g.translateBy(x: -70, y: -40)
        g.fill(Path(ellipseIn: CGRect(x: 64, y: (biting ? 30 : 44) - 4, width: 12, height: 8)), with: .color(Food.spoon))
        var handle = Path()
        handle.move(to: CGPoint(x: 72, y: biting ? 32 : 46))
        handle.addLine(to: CGPoint(x: 88, y: biting ? 6 : 18))
        g.stroke(handle, with: .color(Food.spoon), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        label(ctx, countLeft(n - b, "spoonful", "spoonfuls"))
    }

    private func egg(_ ctx: Pen) {
        let b = count("bite")
        bitten(ctx, bites: b, spots: [(50, 30, 16), (36, 54, 14), (64, 62, 14), (50, 90, 18)]) { l in
            l.fill(Path(ellipseIn: CGRect(x: 24, y: 32, width: 52, height: 68)), with: .color(Food.eggWhite))
            l.stroke(Path(ellipseIn: CGRect(x: 24, y: 32, width: 52, height: 68)), with: .color(Food.eggEdge), lineWidth: 2.5)
            dot(l, CGPoint(x: 50, y: 70), 13, Food.yolk)
        }
        label(ctx, countLeft(max(0, 4 - b), "bite", "bites"))
    }

    private func edamame(_ ctx: Pen) {
        let left = max(0, 8 - count("bite"))
        ctx.fill(Path(ellipseIn: CGRect(x: 10, y: 95, width: 80, height: 18)), with: .color(Food.shadow))
        for k in 0..<left {
            let cx = 26 + CGFloat(k % 4) * 16, cy = 58 + CGFloat(k / 4) * 24
            var g = ctx
            g.translateBy(x: cx, y: cy)
            g.rotate(by: .degrees(Double((k * 29) % 50 - 25)))
            g.fill(Path(roundedRect: CGRect(x: -7, y: -16, width: 14, height: 32), cornerRadius: 7), with: .color(Food.pod))
            for j in 0..<3 { dot(g, CGPoint(x: 0, y: -9 + CGFloat(j) * 9), 3.6, Food.bean) }
        }
        label(ctx, countLeft(left, "pod", "pods"))
    }

    private func chocolate(_ ctx: Pen) {
        let b = count("bite"), melt = cue.pose == "bite" ? CGFloat(min(1, into / cue.secs)) : 0
        for k in 0..<2 where k < 2 - b {
            let current = k == 2 - b - 1
            var g = ctx
            g.translateBy(x: 22 + CGFloat(k) * 30, y: 46 + (current ? melt * 6 : 0))
            let sc = current ? 1 - melt * 0.5 : 1
            g.scaleBy(x: sc, y: sc)
            g.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: 26, height: 26), cornerRadius: 3), with: .color(Food.chocolate))
            g.fill(Path(roundedRect: CGRect(x: 4, y: 4, width: 18, height: 18), cornerRadius: 2), with: .color(Food.chocolateDark))
        }
        let left = max(0, 2 - b)
        label(ctx, "\(left) \(left == 1 ? "square" : "squares") left", y: 106)
    }

    private func cucumber(_ ctx: Pen) {
        let left = max(0, 10 - count("bite"))
        for k in 0..<left {
            let row = k / 4
            let c = CGPoint(x: 24 + CGFloat(k % 4) * 17 + CGFloat(row % 2) * 8, y: 50 + CGFloat(row) * 22)
            dot(ctx, c, 9, Food.flesh)
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)), with: .color(Food.rind), lineWidth: 3)
            for j in 0..<3 {
                let a = Double(j) * 2 * Double.pi / 3
                dot(ctx, CGPoint(x: c.x + 3 * CGFloat(cos(a)), y: c.y + 3 * CGFloat(sin(a))), 1.3, Food.seed)
            }
        }
        label(ctx, countLeft(left, "slice", "slices"))
    }

    private func ricecake(_ ctx: Pen) {
        let b = count("bite")
        bitten(ctx, bites: b, spots: [(80, 52, 14), (22, 70, 14), (78, 92, 14), (30, 104, 16), (50, 40, 16)]) { l in
            dot(l, CGPoint(x: 50, y: 72), 34, Food.rice)
            dot(l, CGPoint(x: 50, y: 72), 28, Food.peanut)
            for k in 0..<14 { dot(l, CGPoint(x: 30 + CGFloat((k * 13) % 40), y: 54 + CGFloat((k * 17) % 36)), 1.5, .white.opacity(0.35)) }
        }
        label(ctx, countLeft(max(0, 5 - b), "bite", "bites"))
    }
}
