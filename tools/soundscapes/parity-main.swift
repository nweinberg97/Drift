// Appended to the app's SoundGenerator by parity.sh: renders the music
// sounds exactly as scapes.c writes its WAVs, then compares them with the C
// renders sample for sample (skipping the fades at either end).
import Foundation

let parityRate = 44_100
let parityDir = CommandLine.arguments[1]
let paritySeconds = Int(CommandLine.arguments[2]) ?? 20
let parityScapes: [(String, Soundscape)] = [
    ("late", .lateNight), ("cafe", .rainyCafe), ("piano", .slowPiano), ("guitar", .guitar),
    ("bfocus", .binauralFocus), ("bcalm", .binauralCalm), ("bdeep", .binauralDeep),
]
var parityFailed = false
for (name, scape) in parityScapes {
    let frames = paritySeconds * parityRate
    let left = UnsafeMutablePointer<Float>.allocate(capacity: frames)
    let right = UnsafeMutablePointer<Float>.allocate(capacity: frames)
    let gen = SoundGenerator(soundscape: scape)
    var done = 0
    while done < frames {
        let n = min(512, frames - done)
        gen.render(frameCount: n, left: left + done, right: right + done)
        done += n
    }
    guard let wav = FileManager.default.contents(atPath: "\(parityDir)/\(name).wav"), wav.count >= 44 + frames * 4 else {
        print("\(name): no C render to compare"); parityFailed = true; continue
    }
    let samples: [Int16] = wav.withUnsafeBytes { raw in
        (0..<(frames * 2)).map { Int16(littleEndian: raw.loadUnaligned(fromByteOffset: 44 + $0 * 2, as: Int16.self)) }
    }
    func pcm(_ x: Float) -> Int16 { Int16(max(-1, min(1, Double(x))) * 32767) }
    var worst = 0, differ = 0
    for i in (2 * parityRate)..<(frames - 2 * parityRate) {
        let dl = abs(Int(pcm(left[i])) - Int(samples[2 * i])), dr = abs(Int(pcm(right[i])) - Int(samples[2 * i + 1]))
        worst = max(worst, dl, dr)
        if dl > 0 || dr > 0 { differ += 1 }
    }
    let ok = worst <= 1
    if !ok { parityFailed = true }
    print("\(name): \(ok ? "matches" : "DIFFERS") (largest difference \(worst), \(differ) frames off)")
}
exit(parityFailed ? 1 : 0)
