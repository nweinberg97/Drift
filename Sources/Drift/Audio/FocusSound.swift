import AVFoundation
import Foundation

/// Focus soundscapes. All are generated live on the Mac: nothing to download,
/// nothing licensed, works offline, and they loop forever without a seam.
/// The reference implementation (and preview renderer) is
/// `tools/soundscapes/scapes.c`; keep the two in step.
enum Soundscape: String, CaseIterable, Identifiable {
    enum Category: String, CaseIterable, Identifiable {
        case nature, chill, focus
        var id: String { rawValue }
        var title: String {
            switch self {
            case .nature: return "Nature"
            case .chill: return "Chill"
            case .focus: return "Focus"
            }
        }
        var scapes: [Soundscape] { Soundscape.allCases.filter { $0.category == self } }
    }

    // Nature
    case rain
    case ocean
    case fireplace
    // Chill
    case lofi
    case lateNight
    case rainyCafe
    case slowPiano
    case guitar
    // Focus
    /// Raw value kept from v1 (was "Brown Noise").
    case brownNoise
    case binauralFocus
    case binauralCalm
    case binauralDeep

    var id: String { rawValue }

    /// A saved choice. Ambient and Soft Pad were retired; people who had one
    /// get Slow Piano, the closest sound left.
    init(stored raw: String?) {
        if raw == "ambient" || raw == "ambientMusic" {
            self = .slowPiano
            return
        }
        self = Soundscape(rawValue: raw ?? "") ?? .rain
    }

    var category: Category {
        switch self {
        case .rain, .ocean, .fireplace: return .nature
        case .lofi, .lateNight, .rainyCafe, .slowPiano, .guitar: return .chill
        case .brownNoise, .binauralFocus, .binauralCalm, .binauralDeep: return .focus
        }
    }

    var title: String {
        switch self {
        case .rain: return "Rain"
        case .ocean: return "Ocean"
        case .fireplace: return "Fireplace"
        case .lofi: return "Lo-fi"
        case .lateNight: return "Late Night"
        case .rainyCafe: return "Rainy Café"
        case .slowPiano: return "Slow Piano"
        case .guitar: return "Sunday Guitar"
        case .brownNoise: return "Hush"
        case .binauralFocus: return "Binaural Focus"
        case .binauralCalm: return "Binaural Calm"
        case .binauralDeep: return "Binaural Deep"
        }
    }

    /// One line shown under the picker.
    var subtitle: String {
        switch self {
        case .rain: return "Steady rain with a little room"
        case .ocean: return "Slow waves rolling in and out"
        case .fireplace: return "Low fire with soft crackles"
        case .lofi: return "Slow beat, warm keys, vinyl"
        case .lateNight: return "Dusky keys, a lazy melody, a soft beat"
        case .rainyCafe: return "Jazz piano and brushes, rain outside"
        case .slowPiano: return "Unhurried piano in a quiet room"
        case .guitar: return "Soft fingerpicked acoustic guitar"
        case .brownNoise: return "Deep, smooth noise that masks chatter"
        case .binauralFocus: return "14 Hz beat under warm chords. Use headphones"
        case .binauralCalm: return "10 Hz beat over slow waves. Use headphones"
        case .binauralDeep: return "6 Hz beat, low and spacious. Use headphones"
        }
    }

    var symbol: String {
        switch self {
        case .rain: return "cloud.rain"
        case .ocean: return "water.waves"
        case .fireplace: return "flame"
        case .lofi: return "headphones"
        case .lateNight: return "moon.stars"
        case .rainyCafe: return "cup.and.saucer"
        case .slowPiano: return "pianokeys"
        case .guitar: return "guitars"
        case .brownNoise: return "wind"
        case .binauralFocus: return "brain.head.profile"
        case .binauralCalm: return "brain"
        case .binauralDeep: return "moon.zzz"
        }
    }

    /// Loudness-matching gains measured from the reference renders
    /// (A-weighted, target ≈ −26 dB; the deepest sounds are held back so
    /// their peaks stay clean).
    var gain: Double {
        switch self {
        case .brownNoise: return 1.06
        case .rain: return 0.73
        case .ocean: return 1.97
        case .fireplace: return 1.65
        case .lofi: return 1.19
        case .lateNight: return 1.12
        case .rainyCafe: return 1.28
        case .slowPiano: return 1.84
        case .guitar: return 1.61
        case .binauralFocus: return 1.83
        case .binauralCalm: return 2.03
        case .binauralDeep: return 2.4
        }
    }
}

/// Procedural focus audio on an AVAudioEngine. The engine only runs while
/// sound is actually playing, so it costs nothing the rest of the time.
@MainActor
final class FocusSoundPlayer {
    private var engine: AVAudioEngine?
    private var generator: SoundGenerator?
    private var fadeTimer: Timer?
    private var currentVolume: Float = 0
    private var targetVolume: Float = 0
    private(set) var isPlaying = false
    private var soundscape: Soundscape = .rain
    private var configObserver: NSObjectProtocol?

    init() {
        // macOS stops an audio engine on its own when the output changes:
        // headphones plugged in, AirPods connecting, the Mac waking from
        // sleep. Without this the sound went silent until Temro restarted.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.restartIfStopped(force: true) }
        }
    }

    /// Rebuilds the engine when the system stopped it behind our back.
    func restartIfStopped(force: Bool = false) {
        guard isPlaying else { return }
        if !force, engine?.isRunning == true { return }
        let volume = targetVolume
        engine?.stop()
        engine = nil
        isPlaying = false
        start(soundscape)
        engine?.mainMixerNode.outputVolume = volume
        currentVolume = volume
    }

    /// Brings playback in line with the desired state, fading in or out.
    func update(shouldPlay: Bool, soundscape: Soundscape, volume: Double) {
        let volume = Float(max(0, min(1, volume)))
        if shouldPlay {
            if isPlaying, engine?.isRunning != true {
                targetVolume = volume
                restartIfStopped()
            }
            if !isPlaying || self.soundscape != soundscape {
                start(soundscape)
            }
            fade(to: volume)
        } else if isPlaying {
            fade(to: 0) { [weak self] in self?.stopEngine() }
        }
    }

    private func start(_ soundscape: Soundscape) {
        self.soundscape = soundscape
        if let generator {
            generator.soundscape = soundscape
            if isPlaying { return }
        }

        let engine = AVAudioEngine()
        let generator = generator ?? SoundGenerator(soundscape: soundscape)
        generator.soundscape = soundscape
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2) else { return }

        let source = Self.makeSource(format: format, generator: generator)
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = currentVolume

        do {
            try engine.start()
        } catch {
            NSLog("Drift: focus sound failed to start: \(error.localizedDescription)")
            return
        }
        self.engine = engine
        self.generator = generator
        isPlaying = true
    }

    /// Built outside the main actor: the render block runs on the real-time
    /// audio thread and must not inherit main-actor isolation.
    private nonisolated static func makeSource(format: AVAudioFormat, generator: SoundGenerator) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            generator.render(frameCount: Int(frameCount), into: audioBufferList)
            return noErr
        }
    }

    private func stopEngine() {
        engine?.stop()
        engine = nil
        isPlaying = false
        currentVolume = 0
    }

    /// A short linear ramp — music should never snap on or off.
    private func fade(to target: Float, duration: TimeInterval = 1.4, completion: (() -> Void)? = nil) {
        fadeTimer?.invalidate()
        activeFade = Fade(from: currentVolume, to: target, began: Date(), duration: duration, completion: completion)
        targetVolume = target
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.fadeStep() }
        }
        RunLoop.main.add(timer, forMode: .common)
        fadeTimer = timer
    }

    private struct Fade {
        var from: Float
        var to: Float
        var began: Date
        var duration: TimeInterval
        var completion: (() -> Void)?
    }

    private var activeFade: Fade?

    private func fadeStep() {
        guard let fade = activeFade else {
            fadeTimer?.invalidate()
            return
        }
        let p = Float(min(1, Date().timeIntervalSince(fade.began) / fade.duration))
        currentVolume = fade.from + (fade.to - fade.from) * p
        engine?.mainMixerNode.outputVolume = currentVolume
        if p >= 1 {
            fadeTimer?.invalidate()
            fadeTimer = nil
            activeFade = nil
            fade.completion?()
        }
    }
}

/// Runs on the real-time audio thread: no allocation, no locks — just
/// arithmetic on state allocated up front. Mirrors scapes.c line for line.
final class SoundGenerator: @unchecked Sendable {
    var soundscape: Soundscape

    private static let fs = 44_100.0
    private static let tau = 2 * Double.pi

    // MARK: Primitives

    /// xorshift64*, as in the C reference.
    struct Rng {
        var s: UInt64 = 0x9E37_79B9_7F4A_7C15
        @inline(__always) mutating func next01() -> Double {
            s ^= s >> 12
            s ^= s << 25
            s ^= s >> 27
            return Double((s &* 0x2545_F491_4F6C_DD1D) >> 11) / 9_007_199_254_740_992.0
        }
    }

    private var rng = Rng()

    @inline(__always) private func rnd01() -> Double { rng.next01() }

    @inline(__always) private func white() -> Double { rnd01() * 2 - 1 }

    struct OnePole {
        var y = 0.0
        var a = 0.0
        init(_ fc: Double = 1000) { set(fc) }
        mutating func set(_ fc: Double) { a = 1 - exp(-SoundGenerator.tau * fc / SoundGenerator.fs) }
        @inline(__always) mutating func lp(_ x: Double) -> Double { y += a * (x - y); return y }
        @inline(__always) mutating func hp(_ x: Double) -> Double { x - lp(x) }
    }

    struct Biquad {
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0, z1 = 0.0, z2 = 0.0
        static func lowpass(_ fc: Double, _ q: Double) -> Biquad { var b = Biquad(); b.setLowpass(fc, q); return b }
        static func highpass(_ fc: Double, _ q: Double) -> Biquad { var b = Biquad(); b.setHighpass(fc, q); return b }
        /// Peak gain 1 at `fc`.
        static func bandpass(_ fc: Double, _ q: Double) -> Biquad { var b = Biquad(); b.setBandpass(fc, q); return b }
        mutating func setLowpass(_ fc: Double, _ q: Double) {
            let w = SoundGenerator.tau * fc / SoundGenerator.fs, c = cos(w), s = sin(w), al = s / (2 * q), a0 = 1 + al
            b0 = (1 - c) / 2 / a0; b1 = (1 - c) / a0; b2 = (1 - c) / 2 / a0; a1 = -2 * c / a0; a2 = (1 - al) / a0
        }
        mutating func setHighpass(_ fc: Double, _ q: Double) {
            let w = SoundGenerator.tau * fc / SoundGenerator.fs, c = cos(w), s = sin(w), al = s / (2 * q), a0 = 1 + al
            b0 = (1 + c) / 2 / a0; b1 = -(1 + c) / a0; b2 = (1 + c) / 2 / a0; a1 = -2 * c / a0; a2 = (1 - al) / a0
        }
        mutating func setBandpass(_ fc: Double, _ q: Double) {
            let w = SoundGenerator.tau * fc / SoundGenerator.fs, c = cos(w), s = sin(w), al = s / (2 * q), a0 = 1 + al
            b0 = al / a0; b1 = 0; b2 = -al / a0; a1 = -2 * c / a0; a2 = (1 - al) / a0
        }
        @inline(__always) mutating func run(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    struct Pink {
        var p0 = 0.0, p1 = 0.0, p2 = 0.0, p3 = 0.0, p4 = 0.0, p5 = 0.0, p6 = 0.0
        @inline(__always) mutating func next(_ w: Double) -> Double {
            p0 = 0.99886 * p0 + w * 0.0555179
            p1 = 0.99332 * p1 + w * 0.0750759
            p2 = 0.96900 * p2 + w * 0.1538520
            p3 = 0.86650 * p3 + w * 0.3104856
            p4 = 0.55000 * p4 + w * 0.5329522
            p5 = -0.7616 * p5 - w * 0.0168980
            let out = p0 + p1 + p2 + p3 + p4 + p5 + p6 + w * 0.5362
            p6 = w * 0.115926
            return out * 0.11
        }
    }

    struct Brown {
        var y = 0.0
        @inline(__always) mutating func next(_ w: Double) -> Double { y = (y + 0.02 * w) / 1.02; return y * 3.5 }
    }

    /// Smooth random wander in 0…1 (cosine interpolation between random points).
    struct Wander {
        var a = 0.5, b = 0.5, t = 0.0, step = 0.0
        init(seconds: Double, a: Double, b: Double) { self.a = a; self.b = b; step = 1 / (seconds * SoundGenerator.fs) }
        @inline(__always) mutating func next(_ rng: inout Rng) -> Double {
            t += step
            if t >= 1 { t -= 1; a = b; b = rng.next01() }
            let m = (1 - cos(t * .pi)) * 0.5
            return a + (b - a) * m
        }
    }

    /// Freeverb-style reverb: 4 combs + 2 all-passes per channel.
    final class Reverb {
        private static let combLengths = [1116, 1188, 1277, 1356]
        private static let allPassLengths = [556, 441]
        private static let spread = 23

        private struct Line {
            let buf: UnsafeMutablePointer<Float>
            let len: Int
            var idx = 0
            var store = 0.0
        }

        private var combs: [[Line]]
        private var allPasses: [[Line]]
        let feedback: Double
        let damp: Double

        init(feedback: Double, damp: Double) {
            self.feedback = feedback
            self.damp = damp
            func line(_ n: Int) -> Line {
                let p = UnsafeMutablePointer<Float>.allocate(capacity: n)
                p.initialize(repeating: 0, count: n)
                return Line(buf: p, len: n)
            }
            combs = (0..<2).map { ch in Reverb.combLengths.map { line($0 + ch * Reverb.spread) } }
            allPasses = (0..<2).map { ch in Reverb.allPassLengths.map { line($0 + ch * Reverb.spread) } }
        }

        deinit {
            for row in combs + allPasses { for l in row { l.buf.deallocate() } }
        }

        @inline(__always) func run(_ ch: Int, _ input: Double) -> Double {
            var out = 0.0
            for i in 0..<4 {
                let y = Double(combs[ch][i].buf[combs[ch][i].idx])
                combs[ch][i].store = y * (1 - damp) + combs[ch][i].store * damp
                combs[ch][i].buf[combs[ch][i].idx] = Float(input + combs[ch][i].store * feedback)
                combs[ch][i].idx += 1
                if combs[ch][i].idx >= combs[ch][i].len { combs[ch][i].idx = 0 }
                out += y
            }
            for i in 0..<2 {
                let b = Double(allPasses[ch][i].buf[allPasses[ch][i].idx])
                allPasses[ch][i].buf[allPasses[ch][i].idx] = Float(out + b * 0.5)
                out = b - out
                allPasses[ch][i].idx += 1
                if allPasses[ch][i].idx >= allPasses[ch][i].len { allPasses[ch][i].idx = 0 }
            }
            return out
        }
    }

    /// Short one-shot voices: rain drops (tonal) and fire pops (noise).
    struct Voice {
        var amp = 0.0, decay = 0.0, freq = 0.0, phase = 0.0, glide = 1.0, pan = 0.5
        var tonal = true
        var hp = OnePole(1000)
    }

    private var voices = [Voice](repeating: Voice(), count: 24)

    private func spawn(amp: Double, tau: Double, freq: Double, glide: Double, pan: Double, tonal: Bool, hpHz: Double) {
        for i in 0..<voices.count where voices[i].amp < 1e-4 {
            voices[i] = Voice(amp: amp, decay: exp(-1 / (tau * Self.fs)), freq: freq, phase: 0, glide: glide, pan: pan, tonal: tonal, hp: OnePole(hpHz))
            return
        }
    }

    @inline(__always) private func voicesTick() -> (Double, Double) {
        var l = 0.0, r = 0.0
        for i in 0..<voices.count where voices[i].amp >= 1e-4 {
            var s: Double
            if voices[i].tonal {
                s = sin(voices[i].phase)
                voices[i].phase += Self.tau * voices[i].freq / Self.fs
                voices[i].freq *= voices[i].glide
            } else {
                s = voices[i].hp.hp(white())
            }
            s *= voices[i].amp
            voices[i].amp *= voices[i].decay
            l += s * (1 - voices[i].pan)
            r += s * voices[i].pan
        }
        return (l, r)
    }

    // MARK: Scape state

    // Brown
    private var bnL = Brown(), bnR = Brown()
    private var bnLpL = OnePole(420), bnLpR = OnePole(420), bnLp2L = OnePole(520), bnLp2R = OnePole(520)
    private var bnW: Wander

    // Rain
    private var rnPL = Pink(), rnPR = Pink()
    private var rnHpL = Biquad.highpass(420, 0.6), rnHpR = Biquad.highpass(420, 0.6)
    private var rnLpL = Biquad.lowpass(6500, 0.6), rnLpR = Biquad.lowpass(6500, 0.6)
    private var rnB = Brown()
    private var rnRum = OnePole(180)
    private var rnW: Wander
    private let rnRv = Reverb(feedback: 0.80, damp: 0.4)

    // Ocean
    private var ocPhase = [0.0, 0.55], ocPeriod = [10.5, 11.7]
    private var ocB = [Brown(), Brown()], ocP = [Pink(), Pink()]
    private var ocLp = [Biquad.lowpass(400, 0.5), Biquad.lowpass(400, 0.5)]
    private var ocFoam = [OnePole(2500), OnePole(2500)]
    private let ocRv = Reverb(feedback: 0.78, damp: 0.5)
    private var ocCount = 0

    // Fireplace
    private var fpB = Brown(), fpB2 = Brown()
    private var fpLp = OnePole(420), fpLp2 = OnePole(420), fpHiss = OnePole(3500)
    private var fpP = Pink(), fpFlameP = Pink()
    private var fpFlameHp = Biquad.highpass(350, 0.7), fpFlameLp = Biquad.lowpass(1400, 0.7)
    private var fpFlick: Wander
    private let fpRv = Reverb(feedback: 0.70, damp: 0.5)
    private var fpCluster = 0
    private var fpGap = 0.0

    // Note voices for lo-fi (keys, bass)
    struct Note {
        enum Kind { case keys, bell, bass }
        var kind = Kind.bell
        var f = 0.0, ph = 0.0, mph = 0.0, tph = 0.0
        var amp = 0.0, decay = 0.0, idx = 0.0, idxDecay = 0.0, tIdx = 0.0, tDecay = 0.0
        var pan = 0.5, att = 0.0, attStep = 0.0
    }
    private var notes = [Note](repeating: Note(), count: 32)

    // Lo-fi
    private static let lfChords: [[Double]] = [
        [174.61, 220.00, 261.63, 329.63], // Fmaj7
        [164.81, 196.00, 246.94, 293.66], // Em7
        [146.83, 174.61, 220.00, 261.63], // Dm7
        [130.81, 164.81, 196.00, 246.94], // Cmaj7
    ]
    private static let lfBass: [Double] = [87.31, 82.41, 73.42, 65.41]
    private var lfT = 0.0, lfNext = 0.0, lfStep = 0
    private var kAmp = 0.0, kPh = 0.0, kF = 50.0, sAmp = 0.0, sPh = 0.0, hAmp = 0.0
    private var sHp = OnePole(1200), hHp = OnePole(7000), vHp = OnePole(3000)
    private var lfLp = [Biquad.lowpass(5200, 0.7), Biquad.lowpass(5200, 0.7)]
    private let lfRv = Reverb(feedback: 0.76, damp: 0.5)
    private var lfWowPh = 0.0
    private var lfP = Pink()

    // MARK: Music state (Late Night, Rainy Café, Slow Piano, Sunday Guitar, binaural)

    /// Levels and reverb sends for the music, set from the reference renders.
    private static let lnSend = 0.0148, lnLevel = 0.35, cfSend = 0.020, cfLevel = 0.39
    private static let spSend = 0.023, spLevel = 0.60, gtSend = 0.0145, gtLevel = 1.2
    private static let bbSend = 0.05, bbBrown = 0.69

    /// Felt piano voices; each partial is a rotating phasor (re, im) turned by (c, s).
    struct PianoVoice {
        var m = 0, wait = 0
        var lvl = 0.0, lvlDecay = 0.0, att = 0.0, attStep = 0.0, hold = 0.0, rel = 0.0, relDecay = 0.0
        var thump = 0.0, thumpDecay = 0.0, pan = 0.5
        var thumpLp = OnePole(600)
    }
    private static let pianoPartials = 11
    private var pv = [PianoVoice](repeating: PianoVoice(), count: 20)
    private var pRe = [Double](repeating: 0, count: 220), pIm = [Double](repeating: 0, count: 220)
    private var pC = [Double](repeating: 0, count: 220), pS = [Double](repeating: 0, count: 220)

    /// Electric piano voices (FM).
    struct EPVoice {
        var wait = 0
        var f = 0.0, ph = 0.0, tph = 0.0, amp = 0.0, decay = 0.0, idx = 0.0, idxDecay = 0.0
        var tine = 0.0, tineDecay = 0.0, att = 0.0, attStep = 0.0, hold = 0.0, rel = 0.0, relDecay = 0.0
        var pan = 0.5, send = 0.0
    }
    private var ep = [EPVoice](repeating: EPVoice(), count: 16)

    /// Bass voices: a round sub, or an upright.
    struct BassVoice {
        var f = 0.0, ph = 0.0, amp = 0.0, decay = 0.0, h2 = 0.0, h2Decay = 0.0, h3 = 0.0, h3Decay = 0.0
        var att = 0.0, attStep = 0.0, hold = 0.0, rel = 0.0, relDecay = 0.0, pan = 0.5
    }
    private var bv = [BassVoice](repeating: BassVoice(), count: 4)

    /// Plucked strings; each has its own stretch of `ksBuf`.
    struct KSVoice {
        var n = 0, w = 0, str = -1, wait = 0
        var f = 0.0, c = 0.0, g = 0.0, ap1 = 0.0, lp1 = 0.0, lvl = 0.0, lvlDecay = 0.0, rel = 0.0, relDecay = 0.0
        var att = 0.0, attStep = 0.0, pan = 0.5
    }
    private static let ksVoices = 12, ksLength = 2048
    private var ks = [KSVoice](repeating: KSVoice(), count: SoundGenerator.ksVoices)
    private let ksBuf: UnsafeMutablePointer<Float>

    /// Ping-pong echo, left half then right half.
    private static let echoLength = 65_536
    private let echoBuf: UnsafeMutablePointer<Float>
    private var echoW = 0
    private var echoLp = [OnePole(3000), OnePole(3000)]

    /// A soft pad: four chord tones, each a detuned pair, that crossfades to
    /// the next chord instead of gliding. Layer `cur` is the chord sounding.
    struct ChordPad {
        var f = [Double](repeating: 0, count: 8)    // [layer * 4 + voice]
        var ph = [Double](repeating: 0, count: 16)  // [(layer * 4 + voice) * 2 + detune]
        var g = [0.0, 0.0], tgt = [0.0, 0.0]
        var cur = 0
        var step: Double
        var lp: Biquad
        init(fade: Double, lowpass: Double) {
            step = 1 / (fade * SoundGenerator.fs)
            lp = Biquad.lowpass(lowpass, 0.6)
        }
        mutating func set(_ notes: [Int], rng: inout Rng) {
            let nxt = 1 - cur
            for v in 0..<4 {
                f[nxt * 4 + v] = SoundGenerator.mtof(Double(notes[v]))
                ph[(nxt * 4 + v) * 2] = rng.next01() * SoundGenerator.tau
                ph[(nxt * 4 + v) * 2 + 1] = rng.next01() * SoundGenerator.tau
            }
            tgt[cur] = 0
            tgt[nxt] = 1
            cur = nxt
        }
        mutating func tick() -> Double {
            var sum = 0.0
            for layer in 0..<2 {
                if g[layer] < tgt[layer] {
                    g[layer] = min(tgt[layer], g[layer] + step)
                } else if g[layer] > tgt[layer] {
                    g[layer] = max(tgt[layer], g[layer] - step)
                }
                if g[layer] <= 0 { continue }
                var s = 0.0
                for v in 0..<4 {
                    for d in 0..<2 {
                        let i = (layer * 4 + v) * 2 + d
                        ph[i] += SoundGenerator.tau * f[layer * 4 + v] * (d == 0 ? 0.997 : 1.003) / SoundGenerator.fs
                        if ph[i] > SoundGenerator.tau { ph[i] -= SoundGenerator.tau }
                        s += sin(ph[i]) + 0.2 * sin(2 * ph[i])
                    }
                }
                sum += s * sin(g[layer] * .pi / 2)
            }
            return lp.run(sum)
        }
    }

    /// Drums, softly: a falling-sine kick, a snare of filtered noise with a
    /// short body tone, brushes that swell in, and a closed hat.
    struct Kit {
        var kAmp = 0.0, kPh = 0.0, kF = 46.0, kClick = 0.0, sAmp = 0.0, sTone = 0.0, sPh = 0.0, hAmp = 0.0
        var hDecay = SoundGenerator.decayFor(0.03)
        var bAmp = [0.0, 0.0, 0.0, 0.0], bAtt = [0.0, 0.0, 0.0, 0.0], bNext = 0
        let kFall = SoundGenerator.decayFor(0.035), kDecay = SoundGenerator.decayFor(0.22)
        let clickDecay = SoundGenerator.decayFor(0.002), sDecay = SoundGenerator.decayFor(0.11)
        let toneDecay = SoundGenerator.decayFor(0.05), bDecay = SoundGenerator.decayFor(0.16)
        var sHp = Biquad.highpass(900, 0.7), sLp = Biquad.lowpass(5500, 0.7), sOut = Biquad.lowpass(4200, 0.7)
        var hHp = Biquad.highpass(7000, 0.7), bHp = Biquad.highpass(1500, 0.7), bLp = Biquad.lowpass(6000, 0.7)
        var clickLp = OnePole(3000)

        mutating func kick(_ vel: Double) { kAmp = vel; kF = 116; kClick = 0.15 * vel }
        mutating func snare(_ vel: Double) { sAmp = vel; sTone = 0.5 * vel }
        mutating func hat(_ vel: Double, tau: Double) { hAmp = vel; hDecay = SoundGenerator.decayFor(tau) }
        mutating func brush(_ vel: Double) {
            let i = bNext
            bNext = (bNext + 1) % 4
            bAmp[i] = vel * 0.8
            bAtt[i] = 0
        }
        mutating func tick(_ rng: inout Rng) -> (drums: Double, hats: Double) {
            let kick = sin(kPh) * kAmp + clickLp.lp((rng.next01() * 2 - 1) * 1.7) * kClick
            kPh += SoundGenerator.tau * kF / SoundGenerator.fs
            if kPh > SoundGenerator.tau { kPh -= SoundGenerator.tau }
            kF = 46 + (kF - 46) * kFall
            kAmp *= kDecay
            kClick *= clickDecay
            var sn = sLp.run(sHp.run((rng.next01() * 2 - 1) * 1.7)) * sAmp + sin(sPh) * sTone
            sn = sOut.run(sn)
            sPh += SoundGenerator.tau * 185 / SoundGenerator.fs
            if sPh > SoundGenerator.tau { sPh -= SoundGenerator.tau }
            sAmp *= sDecay
            sTone *= toneDecay
            var env = 0.0
            for i in 0..<4 {
                if bAtt[i] < 1 { bAtt[i] = min(1, bAtt[i] + 1 / (0.012 * SoundGenerator.fs)) }
                env += bAmp[i] * bAtt[i]
                bAmp[i] *= bDecay
            }
            let brush = bLp.run(bHp.run((rng.next01() * 2 - 1) * 1.7)) * env
            let hats = hHp.run((rng.next01() * 2 - 1) * 1.7) * hAmp
            hAmp *= hDecay
            return (kick + sn + brush, hats)
        }
    }

    /// Vinyl: a soft hiss and the odd pop.
    struct Vinyl {
        var lp = Biquad.lowpass(6000, 0.7), hp = Biquad.highpass(300, 0.7), popLp = OnePole(4000)
        mutating func tick(_ rng: inout Rng, level: Double) -> Double {
            let hiss = hp.run(lp.run((rng.next01() * 2 - 1) * 1.7)) * level
            var pop = 0.0
            if rng.next01() < 5 / SoundGenerator.fs {
                let a = 0.05 + 0.2 * rng.next01()
                pop = rng.next01() < 0.5 ? -a : a
            }
            return hiss + popLp.lp(pop)
        }
    }

    // Late Night
    private static let lnProg: [[Int]] = [[55, 59, 62, 66, 69], [54, 57, 61, 64, 71], [52, 55, 59, 62, 66], [57, 61, 64, 66, 67]]
    private static let lnRoot = [43, 42, 40, 45]
    private static let lnPenta = [74, 76, 78, 81, 83, 86]
    private var lnT = 0.0, lnNext = 0.0, lnStep = 0, lnWow = [0.0, 0.0], lnTrem = 0.0
    private var lnKit = Kit()
    private let lnRv = Reverb(feedback: 0.86, damp: 0.45)
    private var lnBassLp = [Biquad.lowpass(300, 0.7), Biquad.lowpass(300, 0.7)], lnDrumLp = Biquad.lowpass(5000, 0.7)
    private var lnOut = [Biquad.lowpass(7200, 0.7), Biquad.lowpass(7200, 0.7)]
    private var lnVinyl = Vinyl()

    // Rainy Café
    private static let cfProg: [[Int]] = [[58, 62, 65, 69], [58, 62, 64, 69], [57, 60, 64, 67], [57, 60, 64, 65]]
    private static let cfWalk: [[Int]] = [[43, 46, 50, 47], [48, 52, 55, 46], [41, 45, 48, 39], [38, 41, 45, 42]]
    private var cfT = 0.0, cfNext = 0.0, cfStep = 0
    private var cfKit = Kit()
    private let cfRv = Reverb(feedback: 0.84, damp: 0.5)
    private var cfBassLp = [Biquad.lowpass(900, 0.7), Biquad.lowpass(900, 0.7)]
    private var cfRainHp = [Biquad.highpass(400, 0.7), Biquad.highpass(400, 0.7)]
    private var cfRainLp = [Biquad.lowpass(5000, 0.7), Biquad.lowpass(5000, 0.7)]
    private var cfOut = [Biquad.lowpass(8500, 0.7), Biquad.lowpass(8500, 0.7)]

    // Slow Piano
    private static let spProg: [[Int]] = [[45, 52, 55, 59, 60, 64], [41, 48, 52, 55, 57, 64], [36, 43, 47, 50, 55, 59], [43, 47, 50, 52, 55, 62]]
    private static let spPat = [0, 2, 3, 4, 5, 4, 3, 2]
    private var spT = 0.0, spNext = 0.0, spStep = 0
    private var spPad = ChordPad(fade: 1.5, lowpass: 1400)
    private let spRv = Reverb(feedback: 0.90, damp: 0.45)
    private var spAirLp = Biquad.lowpass(5000, 0.7), spAirHp = Biquad.highpass(500, 0.7)
    private var spOut = [Biquad.lowpass(7000, 0.7), Biquad.lowpass(7000, 0.7)]

    // Sunday Guitar. Strings low E to high e are 0 to 5; -1 is a string left out.
    private static let gtChords: [[Int]] = [
        [-1, 48, 52, 55, 59, 64], // Cmaj7
        [-1, 45, 52, 55, 60, 64], // Am7
        [41, -1, 53, 57, 60, 64], // Fmaj7
        [43, 47, 50, 55, 59, 64], // G6
        [-1, 48, 52, 55, 59, 64], // Cmaj7
        [40, 47, 52, 55, 62, 67], // Em7
        [41, -1, 53, 57, 60, 64], // Fmaj7
        [43, -1, 50, 55, 60, 67], // Gsus4
    ]
    /// Which strings each eighth plucks: 1 bass, 2 second bass, 4 G, 8 B, 16 high e.
    private static let gtPats: [[Int]] = [[1, 4, 8, 16, 2, 8, 4, 8], [17, 4, 8, 4, 2, 4, 8, 4], [1, 8, 4, 8, 18, 8, 4, 8]]
    private static let gtPan = [0.40, 0.44, 0.48, 0.52, 0.56, 0.60]
    private var gtT = 0.0, gtNext = 0.0, gtStep = 0, gtPat = 0
    private var gtBody: [[Biquad]] = (0..<2).map { _ in
        [Biquad.bandpass(100, 4), Biquad.bandpass(204, 3.5), Biquad.bandpass(410, 2.5), Biquad.bandpass(2500, 0.9)]
    }
    private var gtLp = [Biquad.lowpass(6500, 0.6), Biquad.lowpass(6500, 0.6)]
    private let gtRv = Reverb(feedback: 0.82, damp: 0.45)

    // Binaural: Focus, Calm, Deep
    private static let bbCarrier = [196.0, 174.0, 136.0], bbBeat = [14.0, 10.0, 6.0], bbLevel = [0.60, 0.94, 0.87]
    private static let bbChords: [[[Int]]] = [
        [[50, 57, 61, 64], [47, 54, 57, 61], [43, 50, 54, 57], [45, 52, 54, 57]], // Dmaj9, Bm9, Gmaj7, A6
        [[41, 48, 52, 57], [38, 45, 48, 52], [46, 53, 57, 60], [48, 55, 60, 64]], // Fmaj7, Dm9, Bbmaj7, C
        [[40, 47, 52, 55], [36, 43, 48, 52], [38, 45, 50, 53], [35, 42, 47, 50]], // Em, Cmaj7, Dm, Bm
    ]
    private var bbT = 0.0, bbNextChord = 0.0, bbPh = [0.0, 0.0], bbSwell = 0.0, bbWave = 0.0, bbChord = 0
    private var bbPad = ChordPad(fade: 3, lowpass: 1400)
    private let bbRv = Reverb(feedback: 0.90, damp: 0.5)
    private var bbB = [Brown(), Brown()]
    private var bbBedHp = [Biquad.highpass(25, 0.7), Biquad.highpass(25, 0.7)]
    private var bbBedLp = [Biquad.lowpass(600, 0.7), Biquad.lowpass(600, 0.7)]
    private var bbWaveLp = [Biquad.lowpass(900, 0.7), Biquad.lowpass(900, 0.7)]
    private var bbOut = [Biquad.lowpass(5000, 0.7), Biquad.lowpass(5000, 0.7)]

    // Master
    private var dcL = Biquad.highpass(35, 0.707), dcR = Biquad.highpass(35, 0.707)

    /// The sound actually being rendered, and its level while switching.
    private var playing: Soundscape?
    private var switchGain = 1.0
    private static let switchOut = 1 - exp(-1 / (0.06 * fs))   // about 0.25 s to fade out
    private static let switchIn = 1 - exp(-1 / (0.12 * fs))    // about 0.5 s to come in

    init(soundscape: Soundscape) {
        self.soundscape = soundscape
        bnW = Wander(seconds: 19, a: 0.4, b: 0.7)
        rnW = Wander(seconds: 13, a: 0.6, b: 0.3)
        fpFlick = Wander(seconds: 1.7, a: 0.5, b: 0.8)
        let strings = SoundGenerator.ksVoices * SoundGenerator.ksLength
        let stringBuf = UnsafeMutablePointer<Float>.allocate(capacity: strings)
        stringBuf.initialize(repeating: 0, count: strings)
        ksBuf = stringBuf
        let echo = UnsafeMutablePointer<Float>.allocate(capacity: 2 * SoundGenerator.echoLength)
        echo.initialize(repeating: 0, count: 2 * SoundGenerator.echoLength)
        echoBuf = echo
    }

    deinit {
        ksBuf.deallocate()
        echoBuf.deallocate()
    }

    func render(frameCount: Int, into list: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard buffers.count >= 2,
              let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
              let right = buffers[1].mData?.assumingMemoryBound(to: Float.self)
        else { return }
        render(frameCount: frameCount, left: left, right: right)
    }

    /// The sound itself, into two channels. tools/soundscapes/parity.sh
    /// calls this on Linux to check it against the C reference.
    func render(frameCount: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        // Switching sounds dips the old one out and brings the new one in,
        // instead of cutting over mid-waveform with a click. Everything here
        // runs on the audio thread; `soundscape` is only read.
        let wanted = soundscape
        if playing == nil { playing = wanted }
        for i in 0..<frameCount {
            if wanted != playing, switchGain <= 0 {
                clearVoices()
                playing = wanted
            }
            let target: Double = wanted == playing ? 1 : 0
            switchGain += (target - switchGain) * (target > switchGain ? Self.switchIn : Self.switchOut)
            if target == 0, switchGain < 0.001 { switchGain = 0 }
            let scape = playing ?? wanted
            let gain = scape.gain * switchGain
            var (l, r): (Double, Double)
            switch scape {
            case .brownNoise: (l, r) = brownTick()
            case .rain: (l, r) = rainTick()
            case .ocean: (l, r) = oceanTick()
            case .fireplace: (l, r) = fireTick()
            case .lofi: (l, r) = lofiTick()
            case .lateNight: (l, r) = lateTick()
            case .rainyCafe: (l, r) = cafeTick()
            case .slowPiano: (l, r) = slowTick()
            case .guitar: (l, r) = guitarTick()
            case .binauralFocus: (l, r) = binauralTick(0)
            case .binauralCalm: (l, r) = binauralTick(1)
            case .binauralDeep: (l, r) = binauralTick(2)
            }
            l = Self.softclip(dcL.run(l) * gain)
            r = Self.softclip(dcR.run(r) * gain)
            left[i] = Float(l)
            right[i] = Float(r)
        }
    }

    /// Transparent below 0.7; rounds peaks off smoothly above (never exceeds 1).
    @inline(__always) private static func softclip(_ x: Double) -> Double {
        let a = abs(x)
        if a <= 0.7 { return x }
        let y = 0.7 + 0.3 * tanh((a - 0.7) / 0.3)
        return x < 0 ? -y : y
    }

    // MARK: Scapes

    private func brownTick() -> (Double, Double) {
        let a = bnL.next(white()), b = bnR.next(white())
        let g = 0.88 + 0.12 * bnW.next(&rng)
        // Two gentle low-pass stages: no hiss (it sounded harsh), a little more gain to match.
        let l = bnLp2L.lp(bnLpL.lp(a * 0.8 + b * 0.2)), r = bnLp2R.lp(bnLpR.lp(b * 0.8 + a * 0.2))
        return (l * g * 1.55, r * g * 1.55)
    }

    private func rainTick() -> (Double, Double) {
        let intensity = 0.8 + 0.2 * rnW.next(&rng)
        let l = rnLpL.run(rnHpL.run(rnPL.next(white()))) * intensity * 1.1
        let r = rnLpR.run(rnHpR.run(rnPR.next(white()))) * intensity * 1.1
        let rum = rnRum.lp(rnB.next(white())) * 0.22
        if rnd01() < 55 * intensity / Self.fs {
            let u = rnd01()
            spawn(amp: 0.02 + 0.12 * u * u * u, tau: 0.0025 + 0.004 * rnd01(), freq: 1900 + 2600 * rnd01(),
                  glide: 1.00004, pan: rnd01(), tonal: true, hpHz: 1000)
        }
        let (dl, dr) = voicesTick()
        let wetIn = (l + r) * 0.5 + (dl + dr) * 0.5
        let wl = rnRv.run(0, wetIn * 0.015), wr = rnRv.run(1, wetIn * 0.015)
        return (l + rum + dl + wl, r + rum + dr + wr)
    }

    private func waveEnvelope(_ c: Int) -> Double {
        ocPhase[c] += 1 / (ocPeriod[c] * Self.fs)
        if ocPhase[c] >= 1 { ocPhase[c] -= 1; ocPeriod[c] = 8.5 + 4.5 * rnd01() }
        let p = ocPhase[c]
        if p < 0.38 { let x = p / 0.38; return x * x * (3 - 2 * x) }
        return exp(-(p - 0.38) * 4.2)
    }

    private func oceanTick() -> (Double, Double) {
        var out = (0.0, 0.0)
        for c in 0..<2 {
            let e = waveEnvelope(c)
            if ocCount & 31 == 0 { ocLp[c].setLowpass(260 + 2400 * pow(e, 1.6), 0.55) }
            let src = 0.65 * ocB[c].next(white()) + 0.5 * ocP[c].next(white())
            let body = ocLp[c].run(src) * (0.14 + 0.86 * e)
            let foam = ocFoam[c].hp(white()) * e * e * e * 0.05
            let v = (body + foam) * 1.15
            if c == 0 { out.0 = v } else { out.1 = v }
        }
        ocCount &+= 1
        let wl = ocRv.run(0, (out.0 + out.1) * 0.012), wr = ocRv.run(1, (out.0 + out.1) * 0.012)
        return (out.0 * 0.85 + out.1 * 0.15 + wl, out.1 * 0.85 + out.0 * 0.15 + wr)
    }

    private func fireTick() -> (Double, Double) {
        let flick = 0.8 + 0.2 * fpFlick.next(&rng)
        let roarL = fpLp.lp(fpB.next(white())) * 0.35 * flick
        let roarR = fpLp2.lp(fpB2.next(white())) * 0.35 * flick
        let flame = fpFlameLp.run(fpFlameHp.run(fpFlameP.next(white()))) * 0.55 * flick * flick
        let hiss = fpHiss.hp(fpP.next(white())) * 0.08 * flick
        if fpCluster > 0 {
            fpGap -= 1
            if fpGap <= 0 {
                let u = rnd01()
                spawn(amp: 0.12 + 0.55 * u * u * u, tau: 0.0006 + 0.003 * rnd01(), freq: 0, glide: 1,
                      pan: 0.2 + 0.6 * rnd01(), tonal: false, hpHz: 900 + 2500 * rnd01())
                fpCluster -= 1
                fpGap = (0.004 + 0.03 * rnd01()) * Self.fs
            }
        } else if rnd01() < 3.4 / Self.fs {
            fpCluster = 1 + Int(rnd01() * rnd01() * 6)
            fpGap = 0
        } else if rnd01() < 9 / Self.fs {
            spawn(amp: 0.05 + 0.14 * rnd01(), tau: 0.0005 + 0.0015 * rnd01(), freq: 0, glide: 1,
                  pan: rnd01(), tonal: false, hpHz: 2500)
        }
        let (cl, cr) = voicesTick()
        let wl = fpRv.run(0, (cl + cr) * 0.02), wr = fpRv.run(1, (cl + cr) * 0.02)
        return (roarL + flame + hiss + cl + wl, roarR + flame + hiss + cr + wr)
    }

    // MARK: Notes

    private func noteOn(_ kind: Note.Kind, _ f: Double, _ vel: Double, _ pan: Double) {
        var slot = 0, quiet = Double.greatestFiniteMagnitude
        for i in 0..<notes.count where notes[i].amp < quiet { quiet = notes[i].amp; slot = i }
        var n = Note()
        n.kind = kind; n.f = f; n.amp = vel; n.pan = pan
        switch kind {
        case .keys:
            n.decay = exp(-1 / (1.7 * Self.fs)); n.idx = 1.3; n.idxDecay = exp(-1 / (0.35 * Self.fs))
            n.tIdx = 0.35; n.tDecay = exp(-1 / (0.04 * Self.fs)); n.attStep = 1 / (0.004 * Self.fs)
        case .bell:
            n.decay = exp(-1 / (2.6 * Self.fs)); n.attStep = 1 / (0.008 * Self.fs)
        case .bass:
            n.decay = exp(-1 / (0.55 * Self.fs)); n.attStep = 1 / (0.006 * Self.fs)
        }
        notes[slot] = n
    }

    @inline(__always) private func notesTick(wow: Double) -> (Double, Double) {
        var l = 0.0, r = 0.0
        for i in 0..<notes.count where notes[i].amp >= 1e-5 {
            if notes[i].att < 1 { notes[i].att = min(1, notes[i].att + notes[i].attStep) }
            let f = notes[i].f * wow
            var s: Double
            switch notes[i].kind {
            case .keys:
                s = sin(notes[i].ph + notes[i].idx * sin(notes[i].mph) + notes[i].tIdx * sin(notes[i].tph))
                notes[i].mph += Self.tau * f / Self.fs
                notes[i].tph += Self.tau * f * 14 / Self.fs
                notes[i].idx *= notes[i].idxDecay
                notes[i].tIdx *= notes[i].tDecay
            case .bell:
                let ph = notes[i].ph
                s = sin(ph) + 0.28 * sin(2 * ph) * notes[i].amp + 0.08 * sin(3.01 * ph) * notes[i].amp
            case .bass:
                s = sin(notes[i].ph) + 0.18 * sin(2 * notes[i].ph)
            }
            notes[i].ph += Self.tau * f / Self.fs
            if notes[i].ph > 1e6 {
                notes[i].ph = notes[i].ph.truncatingRemainder(dividingBy: Self.tau)
                notes[i].mph = notes[i].mph.truncatingRemainder(dividingBy: Self.tau)
                notes[i].tph = notes[i].tph.truncatingRemainder(dividingBy: Self.tau)
            }
            s *= notes[i].amp * notes[i].att
            notes[i].amp *= notes[i].decay
            l += s * (1 - notes[i].pan)
            r += s * notes[i].pan
        }
        return (l, r)
    }

    // MARK: Lo-fi

    private func lofiStep(_ step: Int) {
        let bar = (step / 16) % 4, k = step % 16
        let hum = 0.9 + 0.2 * rnd01()
        if k == 0 || k == 7 || k == 10 { kAmp = (k == 0 ? 0.42 : 0.28) * hum; kF = 115 }
        if k == 4 || k == 12 { sAmp = 0.30 * hum }
        if k % 2 == 0 { hAmp = (k % 4 == 0 ? 0.20 : 0.13) * hum }
        if k == 15 && rnd01() < 0.5 { hAmp = 0.06 }
        if k == 0 || k == 10 {
            let vel = (k == 0 ? 0.30 : 0.17) * hum
            for v in 0..<4 { noteOn(.keys, Self.lfChords[bar][v], vel * (v == 0 ? 0.8 : 1.0), 0.2 + 0.2 * Double(v)) }
        }
        if k == 0 || k == 8 { noteOn(.bass, Self.lfBass[bar], 0.17 * hum, 0.5) }
        if k == 14 { noteOn(.bass, Self.lfBass[bar] * 1.5, 0.11 * hum, 0.5) }
    }

    private func lofiTick() -> (Double, Double) {
        let s16 = 60.0 / 74.0 / 4.0, swing = 0.6
        lfT += 1 / Self.fs
        while lfT >= lfNext {
            lofiStep(lfStep)
            lfNext += s16 * 2 * (lfStep % 2 == 0 ? swing : 1 - swing)
            lfStep += 1
        }
        lfWowPh += Self.tau * 0.45 / Self.fs
        if lfWowPh > Self.tau { lfWowPh -= Self.tau }
        let wow = 1 + 0.0025 * sin(lfWowPh)
        let (nl, nr) = notesTick(wow: wow)
        let kick = sin(kPh) * kAmp
        kPh += Self.tau * kF / Self.fs
        if kPh > Self.tau { kPh -= Self.tau }
        kF = 48 + (kF - 48) * 0.9993
        kAmp *= exp(-1 / (0.22 * Self.fs))
        let sn = (sHp.hp(white()) * 0.7 + sin(sPh) * 0.4) * sAmp
        sPh += Self.tau * 185 / Self.fs
        if sPh > Self.tau { sPh -= Self.tau }
        sAmp *= exp(-1 / (0.12 * Self.fs))
        let hat = hHp.hp(white()) * hAmp
        hAmp *= exp(-1 / (0.028 * Self.fs))
        let drums = kick + sn * 0.8
        var l = nl + drums + hat * 0.45, r = nr + drums + hat
        let wl = lfRv.run(0, (nl + nr + sn) * 0.012), wr = lfRv.run(1, (nl + nr + sn) * 0.012)
        l = lfLp[0].run(l + wl)
        r = lfLp[1].run(r + wr)
        l = tanh(l * 1.4) / 1.4
        r = tanh(r * 1.4) / 1.4
        let hiss = vHp.hp(lfP.next(white())) * 0.018
        let pop = rnd01() < 7 / Self.fs ? white() * 0.12 : 0
        return (l + hiss + pop, r + hiss + pop)
    }

    // MARK: Music: shared pieces

    @inline(__always) fileprivate static func mtof(_ m: Double) -> Double { 440 * pow(2, (m - 69) / 12) }
    @inline(__always) fileprivate static func decayFor(_ seconds: Double) -> Double { exp(-1 / (seconds * fs)) }
    @inline(__always) private func hum() -> Double { 0.9 + 0.2 * rnd01() }

    /// Silences every note so the next sound starts clean (runs at the quiet
    /// moment while switching).
    private func clearVoices() {
        for i in notes.indices { notes[i].amp = 0 }
        for i in pv.indices { pv[i].lvl = 0 }
        for i in ep.indices { ep[i].amp = 0 }
        for i in bv.indices { bv[i].amp = 0 }
        for i in ks.indices {
            ks[i].lvl = 0
            ks[i].str = -1
        }
        echoBuf.update(repeating: 0, count: 2 * Self.echoLength)
        bbNextChord = bbT   // binaural: start on its own first chord
        bbChord = 0
    }

    /// Felt piano: inharmonic partials that fade high-first, the lowest three
    /// doubled by a second string a hair out of tune, and a soft hammer thump.
    private func pianoOn(_ f: Double, _ vel: Double, _ dur: Double, _ pan: Double, _ delay: Double) {
        var slot = 0, quiet = Double.greatestFiniteMagnitude
        for i in 0..<pv.count {
            let q = pv[i].lvl * pv[i].rel
            if q < quiet { quiet = q; slot = i }
        }
        let k = pow(220 / max(f, 110), 0.35)
        var m = 0
        for n in 1...8 {
            let nd = Double(n)
            let fn = nd * f * (1 + 0.00035 * nd * nd).squareRoot()
            if fn > 7000 { break }
            let a = pow(vel, 0.6 + 0.15 * nd) / pow(nd, 1.35)
            let r = exp(-1 / (3.2 / (1 + 0.55 * (nd - 1)) * k * Self.fs))
            let strings = n <= 3 ? 2 : 1
            for s in 0..<strings {
                let det = strings == 1 ? 1.0 : (s == 0 ? 0.9997 : 1.0003)
                let w = Self.tau * fn * det / Self.fs, ph = rnd01() * Self.tau
                let j = slot * Self.pianoPartials + m
                pRe[j] = a / Double(strings) * cos(ph)
                pIm[j] = a / Double(strings) * sin(ph)
                pC[j] = r * cos(w)
                pS[j] = r * sin(w)
                m += 1
            }
        }
        var v = PianoVoice()
        v.m = m
        v.wait = Int(delay * Self.fs)
        v.lvl = pow(vel, 0.75)
        v.lvlDecay = exp(-1 / (3.2 * k * Self.fs))
        v.att = 0
        v.attStep = 1 / (0.006 * Self.fs)
        v.hold = dur * Self.fs
        v.rel = 1
        v.relDecay = Self.decayFor(0.15)
        v.thump = 0.25 * vel
        v.thumpDecay = Self.decayFor(0.012)
        v.thumpLp = OnePole(600)
        v.pan = pan
        pv[slot] = v
    }

    @inline(__always) private func pianoTick() -> (Double, Double) {
        var l = 0.0, r = 0.0
        for i in 0..<pv.count where pv[i].lvl * pv[i].rel >= 1e-4 {
            if pv[i].wait > 0 { pv[i].wait -= 1; continue }
            var out = 0.0
            let base = i * Self.pianoPartials
            for k in base..<(base + pv[i].m) {
                let re = pRe[k] * pC[k] - pIm[k] * pS[k]
                pIm[k] = pRe[k] * pS[k] + pIm[k] * pC[k]
                pRe[k] = re
                out += pIm[k]
            }
            if pv[i].att < 1 { pv[i].att = min(1, pv[i].att + pv[i].attStep) }
            let th = pv[i].thumpLp.lp(white()) * pv[i].thump
            pv[i].thump *= pv[i].thumpDecay
            if pv[i].hold > 0 { pv[i].hold -= 1 } else { pv[i].rel *= pv[i].relDecay }
            pv[i].lvl *= pv[i].lvlDecay
            let s = (out + th) * pv[i].att * pv[i].rel * 0.55
            l += s * (1 - pv[i].pan) * 2
            r += s * pv[i].pan * 2
        }
        return (l, r)
    }

    /// Electric piano (FM): a warm body whose brightness falls away, a short
    /// bell-like tine on top, and a slow tremolo shared by every note.
    private func epOn(_ f: Double, _ vel: Double, _ dur: Double, _ pan: Double, _ send: Double, _ delay: Double) {
        var slot = 0, quiet = Double.greatestFiniteMagnitude
        for i in 0..<ep.count {
            let q = ep[i].amp * ep[i].rel
            if q < quiet { quiet = q; slot = i }
        }
        var v = EPVoice()
        v.f = f
        v.amp = vel
        v.decay = Self.decayFor(2.4)
        v.idx = 0.9 + 1.1 * vel
        v.idxDecay = Self.decayFor(0.4)
        v.tine = 0.22 * vel
        v.tineDecay = Self.decayFor(0.05)
        v.attStep = 1 / (0.004 * Self.fs)
        v.hold = dur * Self.fs
        v.rel = 1
        v.relDecay = Self.decayFor(0.12)
        v.pan = pan
        v.send = send
        v.wait = Int(delay * Self.fs)
        ep[slot] = v
    }

    /// Returns the dry mix, then what goes to the echo.
    @inline(__always) private func epTick(wow: Double, trem: Double) -> (Double, Double, Double, Double) {
        var l = 0.0, r = 0.0, sendL = 0.0, sendR = 0.0
        for i in 0..<ep.count where ep[i].amp * ep[i].rel >= 1e-4 {
            if ep[i].wait > 0 { ep[i].wait -= 1; continue }
            let f = ep[i].f * wow
            var s = sin(ep[i].ph + (ep[i].idx + 0.15) * sin(ep[i].ph))
            if ep[i].tine > 1e-4 {
                s += ep[i].tine * sin(ep[i].tph)
                ep[i].tph += Self.tau * f * 14.02 / Self.fs
                if ep[i].tph > Self.tau { ep[i].tph -= Self.tau }
                ep[i].tine *= ep[i].tineDecay
            }
            ep[i].ph += Self.tau * f / Self.fs
            if ep[i].ph > Self.tau { ep[i].ph -= Self.tau }
            if ep[i].att < 1 { ep[i].att = min(1, ep[i].att + ep[i].attStep) }
            ep[i].idx *= ep[i].idxDecay
            if ep[i].hold > 0 { ep[i].hold -= 1 } else { ep[i].rel *= ep[i].relDecay }
            s *= ep[i].amp * ep[i].att * ep[i].rel * trem
            ep[i].amp *= ep[i].decay
            let vl = s * (1 - ep[i].pan) * 2, vr = s * ep[i].pan * 2
            l += vl
            r += vr
            sendL += vl * ep[i].send
            sendR += vr * ep[i].send
        }
        return (l, r, sendL, sendR)
    }

    /// Bass: a round sub, or an upright that's thumpier, its overtones fading fast.
    private func bassOn(upright: Bool, _ f: Double, _ vel: Double, _ dur: Double, _ pan: Double) {
        var slot = 0, quiet = Double.greatestFiniteMagnitude
        for i in 0..<bv.count {
            let q = bv[i].amp * bv[i].rel
            if q < quiet { quiet = q; slot = i }
        }
        var v = BassVoice()
        v.f = f
        v.amp = vel
        v.hold = dur * Self.fs
        v.rel = 1
        v.pan = pan
        if !upright {
            v.decay = Self.decayFor(1.2)
            v.h2 = 0.12; v.h2Decay = 1; v.h3 = 0; v.h3Decay = 1
            v.attStep = 1 / (0.01 * Self.fs)
            v.relDecay = Self.decayFor(0.06)
        } else {
            v.decay = Self.decayFor(0.6)
            v.h2 = 0.35; v.h2Decay = Self.decayFor(0.15); v.h3 = 0.1; v.h3Decay = Self.decayFor(0.08)
            v.attStep = 1 / (0.008 * Self.fs)
            v.relDecay = Self.decayFor(0.05)
        }
        bv[slot] = v
    }

    @inline(__always) private func bassTick() -> (Double, Double) {
        var l = 0.0, r = 0.0
        for i in 0..<bv.count where bv[i].amp * bv[i].rel >= 1e-4 {
            let ph = bv[i].ph
            var s = sin(ph) + bv[i].h2 * sin(2 * ph) + bv[i].h3 * sin(3 * ph)
            bv[i].ph += Self.tau * bv[i].f / Self.fs
            if bv[i].ph > Self.tau { bv[i].ph -= Self.tau }
            if bv[i].att < 1 { bv[i].att = min(1, bv[i].att + bv[i].attStep) }
            if bv[i].hold > 0 { bv[i].hold -= 1 } else { bv[i].rel *= bv[i].relDecay }
            s *= bv[i].amp * bv[i].att * bv[i].rel
            bv[i].amp *= bv[i].decay
            bv[i].h2 *= bv[i].h2Decay
            bv[i].h3 *= bv[i].h3Decay
            l += s * (1 - bv[i].pan) * 2
            r += s * bv[i].pan * 2
        }
        return (l, r)
    }

    /// A plucked string (Karplus-Strong, tuned with an all-pass). The loop
    /// starts as the string's shape at the moment it's let go: a soft
    /// triangle peaked where the finger was, a little texture, rounded off so
    /// it sounds like a fingertip rather than a pick.
    private func ksPluck(string str: Int, _ f: Double, _ vel: Double, bright: Double, t60: Double, pan: Double, delay: Double) {
        // the finger that plucks a string stops what it was still playing
        for i in 0..<ks.count where ks[i].str == str && ks[i].lvl * ks[i].rel >= 1e-4 {
            ks[i].relDecay = Self.decayFor(0.05)
        }
        var slot = 0, quiet = Double.greatestFiniteMagnitude
        for i in 0..<ks.count {
            let q = ks[i].lvl * ks[i].rel
            if q < quiet { quiet = q; slot = i }
        }
        let period = Self.fs / f
        let n = min(Self.ksLength - 2, Int((period - 0.5 - 0.1).rounded(.down)))
        let d = period - 0.5 - Double(n)   // what the all-pass adds, 0.1 to 1.1 samples
        var v = KSVoice()
        v.n = n
        v.w = n
        v.str = str
        v.f = f
        v.wait = Int(delay * Self.fs)
        v.c = (1 - d) / (1 + d)
        // loop gain for this decay time (the averaging filter loses cos(pi f/fs) a lap)
        v.g = min(0.9995, pow(10, -3 / (f * t60)) / cos(Double.pi * f / Self.fs))
        v.lvl = vel
        v.lvlDecay = pow(10, -3 / (t60 * Self.fs))
        v.rel = 1
        v.relDecay = 1
        v.pan = pan
        v.att = 0
        v.attStep = 1 / (0.004 * Self.fs)   // the soft give of a fingertip
        let b = ksBuf + slot * Self.ksLength
        let beta = 0.13 + 0.1 * rnd01()
        var nz = 0.0
        for i in 0..<n {
            let x = Double(i) / Double(n)
            let tri = x < beta ? x / beta : (1 - x) / (1 - beta)
            nz += 0.35 * (white() - nz)
            b[i] = Float(tri * 0.8 + nz * 0.5 * (0.5 - 0.5 * cos(Self.tau * x)))
        }
        b[Self.ksLength - 1] = 0
        // round it off: two one-poles, run a lap first so the end meets the start
        let a = 1 - exp(-Self.tau * (700 + 2600 * bright) / Self.fs)
        var y1 = 0.0, y2 = 0.0, mean = 0.0
        for i in 0..<n {
            y1 += a * (Double(b[i]) - y1)
            y2 += a * (y1 - y2)
        }
        for i in 0..<n {
            y1 += a * (Double(b[i]) - y1)
            y2 += a * (y1 - y2)
            b[i] = Float(y2)
            mean += y2
        }
        mean /= Double(n)
        for i in 0..<n { b[i] = Float((Double(b[i]) - mean) * vel) }
        ks[slot] = v
    }

    @inline(__always) private func ksTick() -> (Double, Double) {
        var l = 0.0, r = 0.0
        let mask = Self.ksLength - 1
        for i in 0..<ks.count where ks[i].lvl * ks[i].rel >= 1e-4 {
            if ks[i].wait > 0 { ks[i].wait -= 1; continue }
            let b = ksBuf + i * Self.ksLength
            let x0 = Double(b[(ks[i].w - ks[i].n) & mask]), x1 = Double(b[(ks[i].w - ks[i].n - 1) & mask])
            let lp = ks[i].g * 0.5 * (x0 + x1)
            let ap = ks[i].c * lp + ks[i].lp1 - ks[i].c * ks[i].ap1
            ks[i].lp1 = lp
            ks[i].ap1 = ap
            b[ks[i].w] = Float(ap)
            ks[i].w = (ks[i].w + 1) & mask
            ks[i].rel *= ks[i].relDecay
            ks[i].lvl *= ks[i].lvlDecay
            if ks[i].att < 1 { ks[i].att = min(1, ks[i].att + ks[i].attStep) }
            let s = x0 * ks[i].rel * ks[i].att
            l += s * (1 - ks[i].pan) * 2
            r += s * ks[i].pan * 2
        }
        return (l, r)
    }

    /// A ping-pong echo whose repeats darken.
    @inline(__always) private func echoRun(_ inL: Double, _ inR: Double, delay: Int, feedback fb: Double) -> (Double, Double) {
        let mask = Self.echoLength - 1
        let rd = (echoW - delay) & mask
        let dl = Double(echoBuf[rd]), dr = Double(echoBuf[Self.echoLength + rd])
        echoBuf[echoW] = Float(inL + echoLp[0].lp(dr) * fb)
        echoBuf[Self.echoLength + echoW] = Float(inR + echoLp[1].lp(dl) * fb)
        echoW = (echoW + 1) & mask
        return (dl, dr)
    }

    // MARK: Late Night

    /// Dusky electric-piano chords, a lazy melody with an echo, a soft swung
    /// beat, a little tape wobble and vinyl.
    private func lateStep(_ step: Int) {
        let bar = step / 16, k = step % 16, c = bar % 4
        let beat = 60.0 / 72.0
        if k == 0 {
            for v in 0..<5 {
                epOn(Self.mtof(Double(Self.lnProg[c][v])), 0.32 * hum(), 2 * beat, 0.3 + 0.1 * Double(v), 0, 0.012 * Double(v))
            }
        }
        if k == 10 && bar % 2 == 1 {
            for v in 0..<5 {
                epOn(Self.mtof(Double(Self.lnProg[c][v])), 0.18 * hum(), beat, 0.3 + 0.1 * Double(v), 0, 0.01 * Double(v))
            }
        }
        if (k == 6 || k == 9 || k == 14) && rnd01() < 0.45 {
            let i = min(5, Int(rnd01() * 6)), vel = 0.2 * hum(), pan = 0.3 + 0.4 * rnd01()
            epOn(Self.mtof(Double(Self.lnPenta[i])), vel, 0.6 * beat, pan, 1, 0)
        }
        if k == 0 { bassOn(upright: false, Self.mtof(Double(Self.lnRoot[c])), 0.55, 2.5 * beat, 0.5) }
        if k == 11 { bassOn(upright: false, Self.mtof(Double(Self.lnRoot[c] + 7)), 0.35, 0.8 * beat, 0.5) }
        if bar < 2 { return }   // the beat comes in after two bars
        if k == 0 || k == 7 || k == 10 { lnKit.kick((k == 0 ? 0.8 : 0.55) * hum()) }
        if k == 4 || k == 12 { lnKit.snare(0.42 * hum()) }
        if k % 2 == 0 { lnKit.hat((k % 4 == 0 ? 0.16 : 0.1) * hum(), tau: 0.03) }
    }

    private func lateTick() -> (Double, Double) {
        let s16 = 60.0 / 72.0 / 4.0, swing = 0.58
        lnT += 1 / Self.fs
        while lnT >= lnNext {
            lateStep(lnStep)
            lnNext += s16 * 2 * (lnStep % 2 == 0 ? swing : 1 - swing)
            lnStep += 1
        }
        lnWow[0] += Self.tau * 0.5 / Self.fs
        if lnWow[0] > Self.tau { lnWow[0] -= Self.tau }
        lnWow[1] += Self.tau * 7.1 / Self.fs
        if lnWow[1] > Self.tau { lnWow[1] -= Self.tau }
        lnTrem += Self.tau * 4.3 / Self.fs
        if lnTrem > Self.tau { lnTrem -= Self.tau }
        let wow = 1 + 0.0006 * sin(lnWow[0]) + 0.0009 * sin(lnWow[1])
        let keys = epTick(wow: wow, trem: 1 + 0.06 * sin(lnTrem))
        let echo = echoRun(keys.2 * 0.35, keys.3 * 0.35, delay: 27_562, feedback: 0.4)   // three sixteenths at 72 bpm
        let kl = keys.0 + echo.0, kr = keys.1 + echo.1
        let wl = lnRv.run(0, (kl + kr) * Self.lnSend), wr = lnRv.run(1, (kl + kr) * Self.lnSend)
        let (bl, br) = bassTick()
        let kit = lnKit.tick(&rng)
        let drums = lnDrumLp.run(kit.drums) * 0.75
        let vin = lnVinyl.tick(&rng, level: 0.010)
        var l = (kl + wl) * 0.9 + lnBassLp[0].run(bl) * 0.9 + drums + kit.hats * 0.38 + vin
        var r = (kr + wr) * 0.9 + lnBassLp[1].run(br) * 0.9 + drums + kit.hats * 0.62 + vin
        l = lnOut[0].run(l) * Self.lnLevel
        r = lnOut[1].run(r) * Self.lnLevel
        return (tanh(l * 1.2) / 1.2, tanh(r * 1.2) / 1.2)
    }

    // MARK: Rainy Café

    /// A jazz piano trio (felt piano, walking upright bass, brushes) in a
    /// warm room, with rain on the window.
    private func cafeStep(_ step: Int) {
        let bar = step / 8, k = step % 8, c = bar % 4, b = k / 2
        let beat = 60.0 / 82.0
        if k == 0 {
            for v in 0..<4 {
                pianoOn(Self.mtof(Double(Self.cfProg[c][v])), 0.42 * hum(), 1.4 * beat, 0.35 + 0.08 * Double(v), 0.018 * Double(v))
            }
        }
        if k == 3 {
            for v in 0..<4 {
                pianoOn(Self.mtof(Double(Self.cfProg[c][v])), 0.28 * hum(), 1.2 * beat, 0.35 + 0.08 * Double(v), 0.014 * Double(v))
            }
        }
        if bar % 2 == 1 && k >= 4 && k <= 6 {   // a short right-hand phrase every other bar
            let pick = min(4, Int(rnd01() * 5))
            let note = pick < 4 ? Self.cfProg[c][pick] + 12 : Self.cfProg[c][1] + 24
            pianoOn(Self.mtof(Double(note)), 0.3 * hum(), 0.5 * beat, 0.6, 0)
        }
        if bar < 1 { return }   // the bass and brushes come in after a bar
        if k % 2 == 0 {
            bassOn(upright: true, Self.mtof(Double(Self.cfWalk[c][b])), 0.6 * hum(), 0.9 * beat, 0.48)
            cfKit.brush(0.18 * hum())
            if b == 1 || b == 3 { cfKit.brush(0.30 * hum()) }
            if k == 0 { cfKit.kick(0.35) }
        } else {
            cfKit.hat(0.06 * hum(), tau: 0.05)
        }
    }

    private func cafeTick() -> (Double, Double) {
        let beat = 60.0 / 82.0, swing = 0.62
        cfT += 1 / Self.fs
        while cfT >= cfNext {
            cafeStep(cfStep)
            cfNext += beat * (cfStep % 2 == 0 ? swing : 1 - swing)
            cfStep += 1
        }
        let (pl, pr) = pianoTick()
        let wl = cfRv.run(0, (pl + pr) * Self.cfSend), wr = cfRv.run(1, (pl + pr) * Self.cfSend)
        let (bl, br) = bassTick()
        let kit = cfKit.tick(&rng)
        let rl = cfRainLp[0].run(cfRainHp[0].run(white() * 1.7)) * 0.035
        let rr = cfRainLp[1].run(cfRainHp[1].run(white() * 1.7)) * 0.035
        if rnd01() < 30 / Self.fs {
            let amp = (0.02 + 0.06 * rnd01()) * 1.7, pan = rnd01() < 0.5 ? 0.0 : 1.0
            spawn(amp: amp, tau: 0.00136, freq: 0, glide: 1, pan: pan, tonal: false, hpHz: 2000)
        }
        let (dl, dr) = voicesTick()
        var l = (pl + wl) * 0.85 + cfBassLp[0].run(bl) * 0.8 + kit.drums * 0.55 + kit.hats * 0.24 + rl + dl
        var r = (pr + wr) * 0.85 + cfBassLp[1].run(br) * 0.8 + kit.drums * 0.55 + kit.hats * 0.56 + rr + dr
        l = cfOut[0].run(l) * Self.cfLevel
        r = cfOut[1].run(r) * Self.cfLevel
        return (tanh(l * 1.2) / 1.2, tanh(r * 1.2) / 1.2)
    }

    // MARK: Slow Piano

    /// Unhurried arpeggios over a quiet pad, in a big soft room.
    private func slowStep(_ step: Int) {
        let bar = step / 8, k = step % 8, c = bar % 4, idx = Self.spPat[k]
        let beat = 60.0 / 58.0
        let vel = (k == 0 ? 0.38 : 0.22) * hum(), delay = 0.008 * rnd01()
        pianoOn(Self.mtof(Double(Self.spProg[c][idx])), vel, (k == 0 ? 3 : 1.2) * beat, 0.3 + 0.07 * Double(idx), delay)
        if k == 0 { spPad.set(Self.spProg[c], rng: &rng) }
        if bar % 4 == 3 && k == 6 {   // one high note closes each turn
            pianoOn(Self.mtof(Double(Self.spProg[c][5] + 12)), 0.2, 2 * beat, 0.7, 0)
        }
    }

    private func slowTick() -> (Double, Double) {
        let eighth = 60.0 / 58.0 / 2.0
        spT += 1 / Self.fs
        while spT >= spNext {
            slowStep(spStep)
            spNext += eighth
            spStep += 1
        }
        let (pl, pr) = pianoTick()
        let wl = spRv.run(0, (pl + pr) * Self.spSend), wr = spRv.run(1, (pl + pr) * Self.spSend)
        let pad = spPad.tick() * 0.0125 * 0.9
        let air = spAirHp.run(spAirLp.run(white() * 1.7)) * 0.004
        var l = pl + wl + pad + air, r = pr + wr + pad + air
        l = spOut[0].run(l) * Self.spLevel
        r = spOut[1].run(r) * Self.spLevel
        return (tanh(l * 1.2) / 1.2, tanh(r * 1.2) / 1.2)
    }

    // MARK: Sunday Guitar

    private func gtPluck(_ str: Int, _ note: Int, _ vel: Double, _ bright: Double, _ t60: Double, _ delay: Double) {
        let jitter = 0.006 * rnd01()
        ksPluck(string: str, Self.mtof(Double(note)), vel, bright: bright, t60: t60, pan: Self.gtPan[str], delay: delay + jitter)
    }

    /// A soft, fingerpicked acoustic guitar: thumb on the bass strings,
    /// fingers on the top three, a new pattern now and then.
    private func guitarStep(_ step: Int) {
        let bar = step / 8, k = step % 8, c = bar % 8
        let ch = Self.gtChords[c]
        if k == 0 {
            // the left hand moves: strings whose note changes stop ringing
            for i in 0..<ks.count where ks[i].lvl * ks[i].rel >= 1e-4 && ks[i].str >= 0 {
                let want = ch[ks[i].str]
                if want < 0 || abs(Self.mtof(Double(want)) - ks[i].f) > 0.5 { ks[i].relDecay = Self.decayFor(0.12) }
            }
            gtPat = c == 0 ? 1 : (rnd01() < 0.7 ? 0 : 2)
        }
        let mask = Self.gtPats[gtPat][k]
        var bass = 0
        while ch[bass] < 0 { bass += 1 }
        var alt = bass + 1
        while ch[alt] < 0 { alt += 1 }
        let h = 0.88 + 0.24 * rnd01()
        if mask & 1 != 0 { gtPluck(bass, ch[bass], 0.46 * h * (k == 0 ? 1.08 : 1.0), 0.25, 5.0, 0) }
        if mask & 2 != 0 { gtPluck(alt, ch[alt], 0.38 * h, 0.3, 4.2, 0) }
        if mask & 4 != 0 { gtPluck(3, ch[3], 0.33 * h, 0.5, 3.4, 0) }
        if mask & 8 != 0 { gtPluck(4, ch[4], 0.35 * h, 0.5, 3.2, 0) }
        if mask & 16 != 0 { gtPluck(5, ch[5], 0.40 * h, 0.55, 3.0, mask & 1 != 0 ? 0.012 : 0) }
        if k == 7 && bar % 2 == 1 && rnd01() < 0.35 {   // now and then a little lift on the top string
            let top = ch[5]
            gtPluck(5, top + (top % 12 == 4 ? 3 : 2), 0.30 * h, 0.55, 2.6, 0)
        }
    }

    /// The guitar's body: its air and wood resonances.
    @inline(__always) private func gtBodyRun(_ c: Int, _ x: Double) -> Double {
        let y = x * 0.8 + gtBody[c][0].run(x) * 0.5 + gtBody[c][1].run(x) * 0.5
            + gtBody[c][2].run(x) * 0.35 + gtBody[c][3].run(x) * 0.15
        return gtLp[c].run(y)
    }

    private func guitarTick() -> (Double, Double) {
        let eighth = 60.0 / 66.0 / 2.0, swing = 0.54
        gtT += 1 / Self.fs
        while gtT >= gtNext {
            guitarStep(gtStep)
            gtNext += eighth * 2 * (gtStep % 2 == 0 ? swing : 1 - swing)
            gtStep += 1
        }
        let (sl, sr) = ksTick()
        let bodyL = gtBodyRun(0, sl), bodyR = gtBodyRun(1, sr)
        let wl = gtRv.run(0, (bodyL + bodyR) * Self.gtSend), wr = gtRv.run(1, (bodyL + bodyR) * Self.gtSend)
        let l = (bodyL + wl) * Self.gtLevel, r = (bodyR + wr) * Self.gtLevel
        return (tanh(l * 1.2) / 1.2, tanh(r * 1.2) / 1.2)
    }

    // MARK: Binaural

    /// A tone in each ear a few hertz apart (the difference is the beat)
    /// under a slow pad, with a soft bed. Needs headphones. 0 is Focus (14 Hz
    /// over brown noise), 1 Calm (10 Hz over slow waves), 2 Deep (6 Hz).
    private func binauralTick(_ kind: Int) -> (Double, Double) {
        bbT += 1 / Self.fs
        if bbT >= bbNextChord {
            bbPad.set(Self.bbChords[kind][bbChord % 4], rng: &rng)
            bbChord += 1
            bbNextChord += 12
        }
        bbSwell += Self.tau * 0.05 / Self.fs
        if bbSwell > Self.tau { bbSwell -= Self.tau }
        let swell = 0.85 + 0.15 * sin(bbSwell)
        bbPh[0] += Self.tau * Self.bbCarrier[kind] / Self.fs
        bbPh[1] += Self.tau * (Self.bbCarrier[kind] + Self.bbBeat[kind]) / Self.fs
        if bbPh[0] > Self.tau { bbPh[0] -= Self.tau }
        if bbPh[1] > Self.tau { bbPh[1] -= Self.tau }
        let pad = bbPad.tick() * 0.03
        let wl = bbRv.run(0, pad * Self.bbSend), wr = bbRv.run(1, pad * Self.bbSend)
        var bedL = 0.0, bedR = 0.0
        if kind == 0 {
            bedL = bbBedLp[0].run(bbBedHp[0].run(bbB[0].next(white()))) * Self.bbBrown
            bedR = bbBedLp[1].run(bbBedHp[1].run(bbB[1].next(white()))) * Self.bbBrown
        } else if kind == 1 {
            bbWave += Self.tau / (9.5 * Self.fs)
            if bbWave > Self.tau { bbWave -= Self.tau }
            let e = (0.35 + 0.65 * (0.5 + 0.5 * sin(bbWave))) * 0.12
            bedL = bbWaveLp[0].run(white() * 1.7) * e
            bedR = bbWaveLp[1].run(white() * 1.7) * e
        }
        var l = sin(bbPh[0]) * 0.11 * swell + pad + wl + bedL
        var r = sin(bbPh[1]) * 0.11 * swell + pad + wr + bedR
        l = bbOut[0].run(l) * Self.bbLevel[kind]
        r = bbOut[1].run(r) * Self.bbLevel[kind]
        return (tanh(l * 1.2) / 1.2, tanh(r * 1.2) / 1.2)
    }
}
