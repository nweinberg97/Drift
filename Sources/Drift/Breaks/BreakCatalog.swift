import CoreGraphics
import DriftCore
import Foundation

// The guided-break library: what to do on each kind of break, as a short
// sequence of cues ("Twist left", 2 seconds, pose "twistL") repeated a number
// of times. Generated from the website's break catalog (docs/breaks.html) so
// the app and the site show the same 61 activities.

/// One cue: what to say, for how long, and which pose or picture to show.
struct BreakCue: Equatable {
    let text: String
    let secs: Double
    let pose: String
    /// For rhythmic moves, a second pose to swing between each second.
    let alt: String?

    init(_ text: String, _ secs: Double, _ pose: String, alt: String? = nil) {
        self.text = text
        self.secs = secs
        self.pose = pose
        self.alt = alt
    }
}

/// One activity, like "Shoulder rolls" or "A glass of water".
struct BreakExercise: Identifiable, Equatable {
    struct Step: Equatable {
        let cue: BreakCue
        /// Which repetition this is (1-based), or 0 for a setup or closing cue.
        let rep: Int
    }

    let kind: BreakKind
    let slug: String
    let name: String
    let area: String
    let why: String
    let reps: Int
    /// The picture to draw instead of a standing figure: "walk", "glass", "apple"…
    let viz: String?
    /// For walks: "out", "sun", "in", "hall" or "stairs".
    let scene: String?
    let pace: Double
    /// For drinks: "water", "lemon", "mint"…
    let tint: String?
    /// Every cue in order, with repetitions laid out.
    let steps: [Step]
    /// Seconds for one pass through `steps`.
    let cycle: Double

    var id: String { "\(kind.rawValue).\(slug)" }

    init(_ kind: BreakKind, _ slug: String, _ name: String, _ area: String, _ why: String,
         setup: BreakCue? = nil, rep: [BreakCue], reps: Int, tail: BreakCue? = nil,
         viz: String? = nil, scene: String? = nil, pace: Double = 1, tint: String? = nil) {
        self.kind = kind
        self.slug = slug
        self.name = name
        self.area = area
        self.why = why
        self.reps = reps
        self.viz = viz
        self.scene = scene
        self.pace = pace
        self.tint = tint
        var steps: [Step] = []
        if let setup { steps.append(Step(cue: setup, rep: 0)) }
        for r in 0..<max(1, reps) { for c in rep { steps.append(Step(cue: c, rep: r + 1)) } }
        if let tail { steps.append(Step(cue: tail, rep: 0)) }
        self.steps = steps
        self.cycle = max(1, steps.reduce(0) { $0 + $1.cue.secs })
    }

    static func == (a: BreakExercise, b: BreakExercise) -> Bool { a.id == b.id }

    /// The picture's clock. Movements loop. Snacks and drinks are stretched
    /// over the whole break, so the apple starts whole and the last bite lands
    /// as the break ends, and they stay finished rather than starting again.
    func pictureTime(elapsed: Double, length: Double) -> Double {
        guard kind == .snack || kind == .hydrate else { return elapsed }
        return min(cycle - 0.001, max(0, elapsed) * cycle / max(1, length))
    }

    /// Where the break is after `elapsed` seconds. The cues loop if the break
    /// runs longer than one pass.
    func position(at elapsed: Double) -> (index: Int, into: Double) {
        var t = elapsed.truncatingRemainder(dividingBy: cycle)
        if t < 0 { t += cycle }
        for (i, s) in steps.enumerated() {
            if t < s.cue.secs { return (i, t) }
            t -= s.cue.secs
        }
        return (steps.count - 1, steps.last?.cue.secs ?? 0)
    }
}

enum BreakCatalog {
    /// Suggested break lengths, in seconds.
    static let length: [BreakKind: TimeInterval] = [.move: 300, .workout: 300, .walk: 600, .hydrate: 180, .snack: 300, .breathe: 120]

    /// The kinds whose activities are movements, which get a safety note.
    static func isExercise(_ kind: BreakKind) -> Bool { kind == .move || kind == .workout }

    static func find(kind: BreakKind, name: String) -> BreakExercise? {
        all.first { $0.kind == kind && $0.name == name }
    }

    /// In each kind, the everyday ones come first.
    static let all: [BreakExercise] = [
        // Move
        BreakExercise(.move, "reach-for-the-sky", "Reach for the sky", "Whole body", "A full stretch, top to bottom.", rep: [BreakCue("Reach up tall", 4, "reach", alt: nil), BreakCue("Arms down, shake out", 2, "stand", alt: nil)], reps: 5),
        BreakExercise(.move, "side-bends", "Side bends", "Sides", "Stretches the muscles along your ribs and waist.", rep: [BreakCue("Reach over to the left", 4, "sideL", alt: nil), BreakCue("Back to centre", 1.5, "stand", alt: nil), BreakCue("Reach over to the right", 4, "sideR", alt: nil), BreakCue("Back to centre", 1.5, "stand", alt: nil)], reps: 4),
        BreakExercise(.move, "arm-circles", "Arm circles", "Shoulders", "Warms up stiff shoulders.", setup: BreakCue("Arms out to the sides", 3, "tpose", alt: nil), rep: [BreakCue("Small circles forward", 8, "circA", alt: "circB"), BreakCue("Now backward", 8, "circB", alt: "circA")], reps: 2),
        BreakExercise(.move, "cross-body-shoulder-stretch", "Cross-body shoulder stretch", "Shoulders", "Stretches the back of the shoulder.", rep: [BreakCue("Left arm across, hold it at the elbow", 15, "crossL", alt: nil), BreakCue("Switch to the right arm", 15, "crossR", alt: nil)], reps: 1),
        BreakExercise(.move, "triceps-stretch", "Triceps stretch", "Arms", "Stretches the backs of your arms and your sides.", rep: [BreakCue("Left hand behind your head, press the elbow", 15, "triL", alt: nil), BreakCue("Switch sides", 15, "triR", alt: nil)], reps: 1),
        BreakExercise(.move, "standing-quad-stretch", "Standing quad stretch", "Thighs", "Stretches the fronts of your legs. Hold a desk for balance.", rep: [BreakCue("Left heel to your seat, hold the ankle", 15, "quadL", alt: nil), BreakCue("Switch legs", 15, "quadR", alt: nil)], reps: 1),
        BreakExercise(.move, "overhead-reach", "Overhead reach", "Sides", "One arm up at a time, as high as it goes.", rep: [BreakCue("Left arm up high", 3, "reachArmL", alt: nil), BreakCue("Down", 1, "stand", alt: nil), BreakCue("Right arm up high", 3, "reachArmR", alt: nil), BreakCue("Down", 1, "stand", alt: nil)], reps: 5),
        BreakExercise(.move, "march-in-place", "March in place", "Whole body", "Gets your blood moving without leaving your desk.", rep: [BreakCue("Left knee up", 0.8, "marchL", alt: nil), BreakCue("Right knee up", 0.8, "marchR", alt: nil)], reps: 40),
        BreakExercise(.move, "side-leg-lifts", "Side leg lifts", "Hips", "Hold your desk for balance. Wakes up your hips.", rep: [BreakCue("Left leg out to the side", 1.5, "liftL", alt: nil), BreakCue("Down", 1.2, "stand", alt: nil), BreakCue("Right leg out to the side", 1.5, "liftR", alt: nil), BreakCue("Down", 1.2, "stand", alt: nil)], reps: 8),
        BreakExercise(.move, "knee-hugs", "Knee hugs", "Hips and back", "Hold a desk if you need to. Loosens your hips and lower back.", rep: [BreakCue("Hug your left knee in", 3, "kneeHugL", alt: nil), BreakCue("Down", 1, "stand", alt: nil), BreakCue("Hug your right knee in", 3, "kneeHugR", alt: nil), BreakCue("Down", 1, "stand", alt: nil)], reps: 5),
        BreakExercise(.move, "shake-it-out", "Shake it out", "Whole body", "Loose arms, loose hands. A bit silly, and it works.", rep: [BreakCue("Shake out your arms and hands", 8, "shakeA", alt: "shakeB"), BreakCue("Stand still, breathe", 2, "stand", alt: nil)], reps: 4),
        BreakExercise(.move, "hamstring-stretch", "Hamstring stretch", "Backs of legs", "Heel down, knee straight, lean only as far as feels easy.", setup: BreakCue("Stand tall", 3, "sideStand", alt: nil), rep: [BreakCue("One heel forward, hands on your thigh, lean in", 15, "hamStretch", alt: nil), BreakCue("Stand up slowly", 3, "sideStand", alt: nil), BreakCue("Switch legs and lean in", 15, "hamStretch", alt: nil), BreakCue("Stand up slowly", 3, "sideStand", alt: nil)], reps: 1),
        BreakExercise(.move, "calf-stretch-at-the-wall", "Calf stretch at the wall", "Calves", "Hands on the wall, one foot back, back heel down.", setup: BreakCue("Hands on the wall", 3, "wallOut", alt: nil), rep: [BreakCue("Step one foot back, press the heel down", 20, "calfWall", alt: nil), BreakCue("Switch legs", 20, "calfWall", alt: nil)], reps: 1, scene: "wall"),
        BreakExercise(.move, "arm-swings", "Arm swings", "Shoulders", "Easy swings forward and back to loosen your shoulders.", rep: [BreakCue("Swing forward", 1, "armFwd", alt: nil), BreakCue("And back", 1, "armBack", alt: nil)], reps: 20),
        BreakExercise(.move, "reach-to-your-knees", "Reach to your knees", "Back", "A gentle bend for a stiff back. Keep your knees soft.", setup: BreakCue("Stand tall", 3, "sideStand", alt: nil), rep: [BreakCue("Slide your hands down to your knees", 4, "kneesBend", alt: nil), BreakCue("Roll up slowly", 3, "sideStand", alt: nil)], reps: 5),
        // Workout
        BreakExercise(.workout, "step-jacks", "Step jacks", "Cardio", "Jumping jacks without the jump. Quiet enough for an office.", rep: [BreakCue("Step out, arms up", 1.4, "jack", alt: nil), BreakCue("Step in, arms down", 1.4, "stand", alt: nil)], reps: 15),
        BreakExercise(.workout, "wall-push-ups", "Wall push-ups", "Chest and arms", "Push-ups standing up. Easy on the wrists, fine in any office.", setup: BreakCue("Hands on the wall, shoulder height", 3, "wallOut", alt: nil), rep: [BreakCue("Lean in slowly", 1.6, "wallIn", alt: nil), BreakCue("Push back", 1.4, "wallOut", alt: nil)], reps: 12, scene: "wall"),
        BreakExercise(.workout, "desk-push-ups", "Desk push-ups", "Chest and arms", "A step harder than the wall. Use a desk that won't slide.", setup: BreakCue("Hands on the edge of your desk", 3, "deskOut", alt: nil), rep: [BreakCue("Lower your chest", 1.6, "deskIn", alt: nil), BreakCue("Push back up", 1.4, "deskOut", alt: nil)], reps: 10, scene: "desk"),
        BreakExercise(.workout, "chair-squats", "Chair squats", "Legs", "Sit down and stand up, without using your hands.", setup: BreakCue("Stand in front of your chair", 3, "chairUp", alt: nil), rep: [BreakCue("Sit back until you touch the seat", 1.8, "chairDown", alt: nil), BreakCue("Stand up tall", 1.6, "chairUp", alt: nil)], reps: 10, scene: "chair"),
        BreakExercise(.workout, "calf-raises", "Calf raises", "Calves", "Wakes up your legs and helps blood flow after sitting.", setup: BreakCue("Stand tall, hand on the desk if you like", 3, "sideStand", alt: nil), rep: [BreakCue("Up onto your toes", 1.2, "sideToes", alt: nil), BreakCue("Slowly down", 1.4, "sideStand", alt: nil)], reps: 15),
        BreakExercise(.workout, "standing-knee-to-elbow", "Standing knee to elbow", "Core", "A standing crunch. Bring knee and opposite elbow together.", rep: [BreakCue("Left knee to right elbow", 1.2, "crunchL", alt: nil), BreakCue("Right knee to left elbow", 1.2, "crunchR", alt: nil)], reps: 12),
        BreakExercise(.workout, "wall-sit", "Wall sit", "Legs", "Back against the wall, thighs level. Harder than it looks.", setup: BreakCue("Back to the wall, slide down", 4, "wallSit", alt: nil), rep: [BreakCue("Hold", 30, "wallSit", alt: nil), BreakCue("Stand and shake out", 10, "sideStand", alt: nil)], reps: 4, scene: "wallBehind"),
        BreakExercise(.workout, "stair-climb", "Stair climb", "Legs and heart", "Up and down a flight of stairs, at a steady pace. Hold the rail.", rep: [BreakCue("Steady steps", 4, "walk", alt: nil)], reps: 30, viz: "stairs"),
        // Walk
        BreakExercise(.walk, "walk-around-the-block", "Walk around the block", "Outside", "Leave your phone on the desk.", rep: [BreakCue("Walk at an easy pace", 4, "walk", alt: nil)], reps: 120, viz: "walk", scene: "out"),
        BreakExercise(.walk, "step-outside", "Step outside", "Daylight", "A few minutes of daylight helps your mood and your sleep.", rep: [BreakCue("Walk slowly, look up", 10, "walk", alt: nil)], reps: 30, viz: "walk", scene: "sun", pace: 0.85),
        BreakExercise(.walk, "lap-of-the-house", "Lap of the house", "Indoors", "Every room, no stopping to tidy.", rep: [BreakCue("Keep moving", 4, "walk", alt: nil)], reps: 60, viz: "walk", scene: "in"),
        BreakExercise(.walk, "walking-call", "Walking call", "Connection", "Call someone you like and walk while you talk.", rep: [BreakCue("Walk and talk", 4, "walk", alt: nil)], reps: 120, viz: "walk", scene: "out"),
        BreakExercise(.walk, "brisk-walk", "Brisk walk", "Heart", "Fast enough that talking takes a little effort.", rep: [BreakCue("Pick up the pace", 4, "walk", alt: nil)], reps: 120, viz: "walk", scene: "out", pace: 1.5),
        BreakExercise(.walk, "gratitude-walk", "Gratitude walk", "Mood", "Think of three good things from today as you go.", rep: [BreakCue("One good thing", 40, "walk", alt: nil), BreakCue("Another", 40, "walk", alt: nil), BreakCue("And one more", 40, "walk", alt: nil)], reps: 2, viz: "walk", scene: "sun"),
        BreakExercise(.walk, "hallway-laps", "Hallway laps", "Indoors", "A few easy laps of the hallway or office.", rep: [BreakCue("Walk to the end and back", 4, "walk", alt: nil)], reps: 60, viz: "walk", scene: "hall"),
        BreakExercise(.walk, "walk-to-the-window", "Walk to the window", "Eyes", "Walk over and look at something far away for a minute.", rep: [BreakCue("Walk over", 4, "walk", alt: nil)], reps: 60, viz: "walk", scene: "in"),
        BreakExercise(.walk, "walk-while-you-think", "Walk while you think", "Ideas", "Take the problem you are stuck on with you.", rep: [BreakCue("Walk, let it turn over", 4, "walk", alt: nil)], reps: 90, viz: "walk", scene: "out"),
        BreakExercise(.walk, "one-song-walk", "One-song walk", "Mood", "Put on one song you like and walk until it ends.", rep: [BreakCue("Walk to the music", 4, "walk", alt: nil)], reps: 50, viz: "walk", scene: "in"),
        BreakExercise(.walk, "easy-stroll", "Easy stroll", "Calm", "No goal, no hurry.", rep: [BreakCue("Slow and easy", 5, "walk", alt: nil)], reps: 60, viz: "walk", scene: "out", pace: 0.8),
        BreakExercise(.walk, "walk-to-a-coworker", "Walk to a coworker", "Connection", "Ask in person instead of sending a message.", rep: [BreakCue("Walk over", 4, "walk", alt: nil)], reps: 40, viz: "walk", scene: "hall"),
        // Hydrate
        BreakExercise(.hydrate, "a-glass-of-water", "A glass of water", "Water", "Most afternoon slumps are partly thirst.", setup: BreakCue("Fill a glass", 10, "fill", alt: nil), rep: [BreakCue("Slow sip", 4, "sip", alt: nil), BreakCue("Breathe", 3, "rest", alt: nil)], reps: 8, viz: "glass", tint: "water"),
        BreakExercise(.hydrate, "refill-your-bottle", "Refill your bottle", "Water", "Fill it to the top and bring it back.", setup: BreakCue("Walk to the tap", 20, "walk", alt: nil), rep: [BreakCue("Fill it to the top", 4, "fill", alt: nil)], reps: 5, viz: "bottle"),
        BreakExercise(.hydrate, "green-tea", "Green tea", "Tea", "Gentle caffeine for a morning lift.", setup: BreakCue("Steep about two minutes", 15, "steep", alt: nil), rep: [BreakCue("Warm sip", 5, "sip", alt: nil), BreakCue("Breathe", 5, "rest", alt: nil)], reps: 8, viz: "mug", tint: "green"),
        BreakExercise(.hydrate, "lemon-water", "Lemon water", "Water", "A slice of lemon makes plain water easier to finish.", setup: BreakCue("Add a slice of lemon", 8, "fill", alt: nil), rep: [BreakCue("Sip", 4, "sip", alt: nil), BreakCue("Breathe", 3, "rest", alt: nil)], reps: 8, viz: "glass", tint: "lemon"),
        BreakExercise(.hydrate, "sparkling-water", "Sparkling water", "Water", "All the fizz of a soda, none of the sugar.", setup: BreakCue("Pour a glass", 8, "fill", alt: nil), rep: [BreakCue("Sip", 4, "sip", alt: nil), BreakCue("Breathe", 3, "rest", alt: nil)], reps: 8, viz: "glass", tint: "sparkling"),
        BreakExercise(.hydrate, "peppermint-tea", "Peppermint tea", "Herbal tea", "Caffeine-free and good after a meal.", setup: BreakCue("Steep for a few minutes", 20, "steep", alt: nil), rep: [BreakCue("Warm sip", 5, "sip", alt: nil), BreakCue("Hold the mug, breathe", 5, "rest", alt: nil)], reps: 8, viz: "mug", tint: "mint"),
        BreakExercise(.hydrate, "chamomile-tea", "Chamomile tea", "Herbal tea", "Caffeine-free. Good later in the day.", setup: BreakCue("Steep for a few minutes", 20, "steep", alt: nil), rep: [BreakCue("Warm sip", 5, "sip", alt: nil), BreakCue("Hold the mug, breathe", 5, "rest", alt: nil)], reps: 8, viz: "mug", tint: "chamomile"),
        // Snack
        BreakExercise(.snack, "an-apple", "An apple", "Fruit", "Fibre and a little natural sugar. Eat it away from the screen.", rep: [BreakCue("Slow bite", 6, "bite", alt: nil), BreakCue("Chew, look around the room", 6, "chew", alt: nil)], reps: 8, viz: "apple"),
        BreakExercise(.snack, "a-banana", "A banana", "Fruit", "Quick energy and potassium.", rep: [BreakCue("Bite", 6, "bite", alt: nil), BreakCue("Chew slowly", 6, "chew", alt: nil)], reps: 6, viz: "banana"),
        BreakExercise(.snack, "handful-of-nuts", "Handful of nuts", "Protein and fats", "A small handful, not the bag. Steady energy for hours.", rep: [BreakCue("Take one", 5, "bite", alt: nil), BreakCue("Chew slowly", 5, "chew", alt: nil)], reps: 10, viz: "nuts"),
        BreakExercise(.snack, "greek-yogurt", "Greek yogurt", "Protein", "Protein that keeps you full until the next meal.", rep: [BreakCue("A spoonful", 6, "bite", alt: nil), BreakCue("Savour it", 5, "chew", alt: nil)], reps: 8, viz: "yogurt"),
        BreakExercise(.snack, "carrots-and-hummus", "Carrots and hummus", "Vegetables", "Crunchy, filling, and the hummus adds protein.", rep: [BreakCue("Dip and bite", 6, "bite", alt: nil), BreakCue("Chew", 5, "chew", alt: nil)], reps: 6, viz: "carrots"),
        BreakExercise(.snack, "a-bowl-of-berries", "A bowl of berries", "Fruit", "Sweet, full of fibre and antioxidants.", rep: [BreakCue("A few berries", 5, "bite", alt: nil), BreakCue("Chew slowly", 5, "chew", alt: nil)], reps: 9, viz: "berries"),
        BreakExercise(.snack, "an-orange", "An orange", "Fruit", "Vitamin C, and peeling it is a break in itself.", setup: BreakCue("Peel it slowly", 20, "peel", alt: nil), rep: [BreakCue("One segment", 5, "bite", alt: nil), BreakCue("Chew", 5, "chew", alt: nil)], reps: 8, viz: "orange"),
        BreakExercise(.snack, "a-boiled-egg", "A boiled egg", "Protein", "Simple protein, ready in the fridge.", rep: [BreakCue("Bite", 6, "bite", alt: nil), BreakCue("Chew", 6, "chew", alt: nil)], reps: 4, viz: "egg"),
        BreakExercise(.snack, "edamame", "Edamame", "Protein", "Plant protein you pop straight from the pod.", rep: [BreakCue("Pop a pod", 5, "bite", alt: nil), BreakCue("Chew", 4, "chew", alt: nil)], reps: 8, viz: "edamame"),
        BreakExercise(.snack, "cucumber-slices", "Cucumber slices", "Vegetables", "Mostly water, so it hydrates too.", rep: [BreakCue("A slice", 4, "bite", alt: nil), BreakCue("Chew", 4, "chew", alt: nil)], reps: 10, viz: "cucumber"),
        BreakExercise(.snack, "rice-cake-with-peanut-butter", "Rice cake with peanut butter", "Carbs and protein", "Crunchy, light and filling.", rep: [BreakCue("Bite", 6, "bite", alt: nil), BreakCue("Chew slowly", 6, "chew", alt: nil)], reps: 5, viz: "ricecake"),
        // Breathe
        BreakExercise(.breathe, "deep-belly-breaths", "Deep belly breaths", "Calm", "Hand on your belly. Let it rise, not your chest.", rep: [BreakCue("Belly rises", 4, "in", alt: nil), BreakCue("Belly falls", 6, "out", alt: nil)], reps: 10),
        BreakExercise(.breathe, "box-breathing", "Box breathing", "Calm", "In, hold, out, hold for four each. Used by pilots and athletes to steady nerves.", rep: [BreakCue("Breathe in", 4, "in", alt: nil), BreakCue("Hold", 4, "hold", alt: nil), BreakCue("Breathe out", 4, "out", alt: nil), BreakCue("Hold", 4, "hold0", alt: nil)], reps: 6),
        BreakExercise(.breathe, "long-exhales", "Long exhales", "Calm", "Out twice as long as in. Signals your body to settle.", rep: [BreakCue("Breathe in", 4, "in", alt: nil), BreakCue("Long breath out", 8, "out", alt: nil)], reps: 8),
        BreakExercise(.breathe, "4-7-8-breathing", "4-7-8 breathing", "Sleepy calm", "In for 4, hold for 7, out for 8. A deep settle.", rep: [BreakCue("Breathe in through your nose", 4, "in", alt: nil), BreakCue("Hold", 7, "hold", alt: nil), BreakCue("Out through your mouth", 8, "out", alt: nil)], reps: 5),
        BreakExercise(.breathe, "physiological-sigh", "Physiological sigh", "Fast reset", "Two breaths in, one long breath out. The quickest way to calm down.", rep: [BreakCue("Breathe in", 2, "inP", alt: nil), BreakCue("Top up with a short sip of air", 1, "in2", alt: nil), BreakCue("Long, slow breath out", 6, "out", alt: nil)], reps: 10),
        BreakExercise(.breathe, "coherent-breathing", "Coherent breathing", "Balance", "About five and a half seconds in and out. Evens out your heart rate.", rep: [BreakCue("Breathe in", 5.5, "in", alt: nil), BreakCue("Breathe out", 5.5, "out", alt: nil)], reps: 10),
        BreakExercise(.breathe, "humming-breath", "Humming breath", "Calm", "Hum as you breathe out, like a bee. The vibration slows you down.", rep: [BreakCue("Breathe in", 4, "in", alt: nil), BreakCue("Hum as you breathe out", 8, "hum", alt: nil)], reps: 8),
        BreakExercise(.breathe, "triangle-breathing", "Triangle breathing", "Steady", "In, hold, out, three counts each. Easy to remember.", rep: [BreakCue("Breathe in", 3, "in", alt: nil), BreakCue("Hold", 3, "hold", alt: nil), BreakCue("Breathe out", 3, "out", alt: nil)], reps: 12),
    ]
}

/// A point in the 100 x 130 drawing box.
struct Pt: Equatable {
    let x: CGFloat
    let y: CGFloat
    init(_ x: CGFloat, _ y: CGFloat) { self.x = x; self.y = y }
    var cg: CGPoint { CGPoint(x: x, y: y) }
    func mix(_ o: Pt, _ f: CGFloat) -> Pt { Pt(x + (o.x - x) * f, y + (o.y - y) * f) }
}

/// A front-view figure: where each joint is.
struct Pose: Equatable {
    var head, neck, sl, sr, el, er, hl, hr, hipl, hipr, kl, kr, fl, fr: Pt

    func mix(_ o: Pose, _ f: CGFloat) -> Pose {
        Pose(head: head.mix(o.head, f), neck: neck.mix(o.neck, f), sl: sl.mix(o.sl, f), sr: sr.mix(o.sr, f),
             el: el.mix(o.el, f), er: er.mix(o.er, f), hl: hl.mix(o.hl, f), hr: hr.mix(o.hr, f),
             hipl: hipl.mix(o.hipl, f), hipr: hipr.mix(o.hipr, f), kl: kl.mix(o.kl, f), kr: kr.mix(o.kr, f),
             fl: fl.mix(o.fl, f), fr: fr.mix(o.fr, f))
    }

    static let stand = poses["stand"]!

    static let poses: [String: Pose] = [
        // Side views, facing right, for moves that only read from the side.
        "reachArmL": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(36, 16), er: Pt(65, 52), hl: Pt(37, 0), hr: Pt(66, 70), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "reachArmR": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(35, 52), er: Pt(64, 16), hl: Pt(34, 70), hr: Pt(63, 0), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "liftL": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(28, 50), er: Pt(65, 52), hl: Pt(24, 64), hr: Pt(66, 70), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(33, 96), kr: Pt(56, 98), fl: Pt(22, 118), fr: Pt(56, 124)),
        "liftR": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(35, 52), er: Pt(72, 50), hl: Pt(34, 70), hr: Pt(76, 64), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(67, 96), fl: Pt(44, 124), fr: Pt(78, 118)),
        "kneeHugL": Pose(head: Pt(50, 22), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(30, 52), er: Pt(62, 54), hl: Pt(39, 63), hr: Pt(50, 64), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 60), kr: Pt(56, 98), fl: Pt(44, 86), fr: Pt(56, 124)),
        "kneeHugR": Pose(head: Pt(50, 22), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(38, 54), er: Pt(70, 52), hl: Pt(50, 64), hr: Pt(61, 63), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 60), fl: Pt(44, 124), fr: Pt(56, 86)),
        "shakeA": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(26, 48), er: Pt(74, 48), hl: Pt(18, 60), hr: Pt(82, 60), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "shakeB": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(28, 54), er: Pt(72, 54), hl: Pt(24, 70), hr: Pt(76, 70), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(43, 99), kr: Pt(57, 99), fl: Pt(44, 124), fr: Pt(56, 124)),
        "hamStretch": Pose(head: Pt(66, 34), neck: Pt(63, 44), sl: Pt(58, 47), sr: Pt(61, 47), el: Pt(64, 62), er: Pt(67, 62), hl: Pt(70, 74), hr: Pt(72, 74), hipl: Pt(46, 74), hipr: Pt(49, 74), kl: Pt(44, 100), kr: Pt(64, 98), fl: Pt(42, 124), fr: Pt(78, 122)),
        "calfWall": Pose(head: Pt(70, 22), neck: Pt(67, 33), sl: Pt(63, 38), sr: Pt(66, 38), el: Pt(75, 38), er: Pt(78, 38), hl: Pt(88, 36), hr: Pt(90, 36), hipl: Pt(52, 76), hipr: Pt(55, 76), kl: Pt(40, 100), kr: Pt(66, 98), fl: Pt(28, 124), fr: Pt(64, 124)),
        "armFwd": Pose(head: Pt(53, 18), neck: Pt(53, 30), sl: Pt(50, 35), sr: Pt(54, 35), el: Pt(62, 44), er: Pt(64, 44), hl: Pt(74, 36), hr: Pt(76, 36), hipl: Pt(50, 73), hipr: Pt(54, 73), kl: Pt(50, 99), kr: Pt(54, 99), fl: Pt(50, 124), fr: Pt(55, 124)),
        "armBack": Pose(head: Pt(53, 18), neck: Pt(53, 30), sl: Pt(50, 35), sr: Pt(54, 35), el: Pt(44, 52), er: Pt(46, 52), hl: Pt(36, 64), hr: Pt(38, 64), hipl: Pt(50, 73), hipr: Pt(54, 73), kl: Pt(50, 99), kr: Pt(54, 99), fl: Pt(50, 124), fr: Pt(55, 124)),
        "kneesBend": Pose(head: Pt(70, 48), neck: Pt(64, 54), sl: Pt(58, 56), sr: Pt(61, 56), el: Pt(61, 72), er: Pt(64, 72), hl: Pt(60, 90), hr: Pt(63, 90), hipl: Pt(46, 76), hipr: Pt(49, 76), kl: Pt(54, 100), kr: Pt(57, 100), fl: Pt(50, 124), fr: Pt(54, 124)),
        "sideStand": Pose(head: Pt(53, 18), neck: Pt(53, 30), sl: Pt(50, 35), sr: Pt(54, 35), el: Pt(49, 53), er: Pt(54, 53), hl: Pt(50, 70), hr: Pt(55, 70), hipl: Pt(50, 73), hipr: Pt(54, 73), kl: Pt(50, 99), kr: Pt(54, 99), fl: Pt(50, 124), fr: Pt(55, 124)),
        "sideToes": Pose(head: Pt(53, 10), neck: Pt(53, 22), sl: Pt(50, 27), sr: Pt(54, 27), el: Pt(49, 45), er: Pt(54, 45), hl: Pt(50, 62), hr: Pt(55, 62), hipl: Pt(50, 65), hipr: Pt(54, 65), kl: Pt(50, 91), kr: Pt(54, 91), fl: Pt(51, 116), fr: Pt(56, 116)),
        "wallOut": Pose(head: Pt(69, 23), neck: Pt(66, 34), sl: Pt(62, 40), sr: Pt(65, 40), el: Pt(73, 41), er: Pt(76, 41), hl: Pt(86, 42), hr: Pt(89, 42), hipl: Pt(51, 78), hipr: Pt(54, 78), kl: Pt(44, 101), kr: Pt(47, 101), fl: Pt(37, 124), fr: Pt(41, 124)),
        "wallIn": Pose(head: Pt(77, 30), neck: Pt(74, 39), sl: Pt(69, 45), sr: Pt(72, 45), el: Pt(70, 56), er: Pt(74, 57), hl: Pt(86, 44), hr: Pt(89, 44), hipl: Pt(55, 80), hipr: Pt(58, 80), kl: Pt(46, 102), kr: Pt(49, 102), fl: Pt(37, 124), fr: Pt(41, 124)),
        "deskOut": Pose(head: Pt(68, 49), neck: Pt(64, 57), sl: Pt(59, 62), sr: Pt(62, 62), el: Pt(68, 71), er: Pt(72, 71), hl: Pt(80, 80), hr: Pt(84, 80), hipl: Pt(45, 90), hipr: Pt(48, 90), kl: Pt(36, 107), kr: Pt(39, 107), fl: Pt(28, 124), fr: Pt(32, 124)),
        "deskIn": Pose(head: Pt(77, 58), neck: Pt(72, 66), sl: Pt(67, 70), sr: Pt(70, 70), el: Pt(68, 82), er: Pt(72, 83), hl: Pt(80, 80), hr: Pt(84, 80), hipl: Pt(49, 94), hipr: Pt(52, 94), kl: Pt(38, 109), kr: Pt(41, 109), fl: Pt(28, 124), fr: Pt(32, 124)),
        "chairUp": Pose(head: Pt(56, 18), neck: Pt(56, 30), sl: Pt(53, 35), sr: Pt(57, 35), el: Pt(62, 47), er: Pt(66, 47), hl: Pt(72, 52), hr: Pt(76, 52), hipl: Pt(51, 73), hipr: Pt(55, 73), kl: Pt(52, 99), kr: Pt(56, 99), fl: Pt(53, 124), fr: Pt(57, 124)),
        "chairDown": Pose(head: Pt(54, 38), neck: Pt(51, 48), sl: Pt(47, 53), sr: Pt(50, 53), el: Pt(60, 58), er: Pt(64, 58), hl: Pt(72, 56), hr: Pt(76, 56), hipl: Pt(36, 85), hipr: Pt(39, 85), kl: Pt(58, 90), kr: Pt(61, 90), fl: Pt(56, 124), fr: Pt(59, 124)),
        "wallSit": Pose(head: Pt(38, 32), neck: Pt(37, 44), sl: Pt(35, 50), sr: Pt(38, 50), el: Pt(44, 66), er: Pt(47, 66), hl: Pt(56, 82), hr: Pt(59, 82), hipl: Pt(35, 86), hipr: Pt(38, 86), kl: Pt(61, 87), kr: Pt(64, 87), fl: Pt(61, 124), fr: Pt(64, 124)),
        "stand": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(35, 52), er: Pt(65, 52), hl: Pt(34, 70), hr: Pt(66, 70), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "hips": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(28, 52), er: Pt(72, 52), hl: Pt(43, 70), hr: Pt(57, 70), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "twistL": Pose(head: Pt(46, 18), neck: Pt(48, 30), sl: Pt(41, 34), sr: Pt(58, 35), el: Pt(30, 50), er: Pt(67, 52), hl: Pt(43, 70), hr: Pt(57, 70), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "twistR": Pose(head: Pt(54, 18), neck: Pt(52, 30), sl: Pt(42, 35), sr: Pt(59, 34), el: Pt(33, 52), er: Pt(70, 50), hl: Pt(43, 70), hr: Pt(57, 70), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "neckL": Pose(head: Pt(46, 19.5), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(35, 52), er: Pt(65, 52), hl: Pt(34, 70), hr: Pt(66, 70), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "neckR": Pose(head: Pt(54, 19.5), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(35, 52), er: Pt(65, 52), hl: Pt(34, 70), hr: Pt(66, 70), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "chin": Pose(head: Pt(50, 22), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(35, 52), er: Pt(65, 52), hl: Pt(34, 70), hr: Pt(66, 70), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "shrug": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 28), sr: Pt(62, 28), el: Pt(35, 47), er: Pt(65, 47), hl: Pt(34, 65), hr: Pt(66, 65), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "rollBack": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(36, 32), sr: Pt(64, 32), el: Pt(33, 51), er: Pt(67, 51), hl: Pt(34, 70), hr: Pt(66, 70), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "open": Pose(head: Pt(50, 16), neck: Pt(50, 30), sl: Pt(36, 34), sr: Pt(64, 34), el: Pt(33, 54), er: Pt(67, 54), hl: Pt(46, 75), hr: Pt(54, 75), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "reach": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(38, 16), er: Pt(62, 16), hl: Pt(42, 1), hr: Pt(58, 1), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "squat": Pose(head: Pt(50, 34), neck: Pt(50, 46), sl: Pt(38, 50), sr: Pt(62, 50), el: Pt(38, 64), er: Pt(62, 64), hl: Pt(44, 66), hr: Pt(56, 66), hipl: Pt(43, 86), hipr: Pt(57, 86), kl: Pt(36, 102), kr: Pt(64, 102), fl: Pt(44, 124), fr: Pt(56, 124)),
        "toes": Pose(head: Pt(50, 12), neck: Pt(50, 24), sl: Pt(38, 28), sr: Pt(62, 28), el: Pt(35, 46), er: Pt(65, 46), hl: Pt(34, 64), hr: Pt(66, 64), hipl: Pt(44, 66), hipr: Pt(56, 66), kl: Pt(44, 93), kr: Pt(56, 93), fl: Pt(44, 121), fr: Pt(56, 121)),
        "wristA": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(36, 54), er: Pt(64, 54), hl: Pt(40, 42), hr: Pt(60, 42), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "wristB": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(36, 54), er: Pt(64, 54), hl: Pt(44, 46), hr: Pt(56, 46), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "fist": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(30, 50), er: Pt(70, 50), hl: Pt(22, 40), hr: Pt(78, 40), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "lungeL": Pose(head: Pt(50, 24), neck: Pt(50, 36), sl: Pt(38, 40), sr: Pt(62, 40), el: Pt(35, 58), er: Pt(65, 58), hl: Pt(44, 76), hr: Pt(56, 76), hipl: Pt(44, 80), hipr: Pt(56, 80), kl: Pt(36, 100), kr: Pt(60, 114), fl: Pt(34, 124), fr: Pt(66, 124)),
        "lungeR": Pose(head: Pt(50, 24), neck: Pt(50, 36), sl: Pt(38, 40), sr: Pt(62, 40), el: Pt(35, 58), er: Pt(65, 58), hl: Pt(44, 76), hr: Pt(56, 76), hipl: Pt(44, 80), hipr: Pt(56, 80), kl: Pt(40, 114), kr: Pt(64, 100), fl: Pt(34, 124), fr: Pt(66, 124)),
        "walkA": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(32, 50), er: Pt(67, 50), hl: Pt(30, 66), hr: Pt(64, 68), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(42, 97), kr: Pt(58, 96), fl: Pt(40, 123), fr: Pt(60, 120)),
        "walkB": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(33, 50), er: Pt(68, 50), hl: Pt(36, 68), hr: Pt(70, 66), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(42, 96), kr: Pt(58, 97), fl: Pt(40, 120), fr: Pt(60, 123)),
        "sip": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(66, 52), er: Pt(66, 52), hl: Pt(34, 70), hr: Pt(54, 28), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "sipDown": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(35, 52), er: Pt(67, 54), hl: Pt(34, 70), hr: Pt(62, 62), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "far": Pose(head: Pt(50, 17), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(30, 44), er: Pt(65, 52), hl: Pt(40, 34), hr: Pt(66, 70), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "sideL": Pose(head: Pt(41, 21), neck: Pt(44, 32), sl: Pt(34, 38), sr: Pt(56, 32), el: Pt(30, 54), er: Pt(60, 12), hl: Pt(42, 70), hr: Pt(44, 1), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "sideR": Pose(head: Pt(59, 21), neck: Pt(56, 32), sl: Pt(44, 32), sr: Pt(66, 38), el: Pt(40, 12), er: Pt(70, 54), hl: Pt(56, 1), hr: Pt(58, 70), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "tpose": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(22, 34), er: Pt(78, 34), hl: Pt(8, 34), hr: Pt(92, 34), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "circA": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(22, 31), er: Pt(78, 31), hl: Pt(8, 28), hr: Pt(92, 28), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "circB": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(22, 37), er: Pt(78, 37), hl: Pt(8, 40), hr: Pt(92, 40), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "marchL": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(40, 50), er: Pt(68, 50), hl: Pt(46, 62), hr: Pt(64, 66), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(38, 86), kr: Pt(56, 98), fl: Pt(42, 108), fr: Pt(56, 124)),
        "marchR": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(32, 50), er: Pt(60, 50), hl: Pt(36, 66), hr: Pt(54, 62), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(62, 86), fl: Pt(44, 124), fr: Pt(58, 108)),
        "jack": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(26, 20), er: Pt(74, 20), hl: Pt(22, 6), hr: Pt(78, 6), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(38, 98), kr: Pt(62, 98), fl: Pt(32, 124), fr: Pt(68, 124)),
        "triL": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(40, 10), er: Pt(60, 20), hl: Pt(52, 22), hr: Pt(45, 11), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "triR": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(40, 20), er: Pt(60, 10), hl: Pt(55, 11), hr: Pt(48, 22), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "crossL": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(50, 40), er: Pt(63, 48), hl: Pt(70, 40), hr: Pt(54, 41), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "crossR": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(37, 48), er: Pt(50, 40), hl: Pt(46, 41), hr: Pt(30, 40), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "quadL": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(32, 62), er: Pt(74, 44), hl: Pt(30, 88), hr: Pt(86, 50), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 100), kr: Pt(56, 98), fl: Pt(30, 90), fr: Pt(56, 124)),
        "quadR": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(26, 44), er: Pt(68, 62), hl: Pt(14, 50), hr: Pt(70, 88), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 100), fl: Pt(44, 124), fr: Pt(70, 90)),
        "hug": Pose(head: Pt(50, 22), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(32, 46), er: Pt(68, 46), hl: Pt(46, 48), hr: Pt(54, 48), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "tuck": Pose(head: Pt(50, 21), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(35, 52), er: Pt(65, 52), hl: Pt(34, 70), hr: Pt(66, 70), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "hipCL": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(26, 52), er: Pt(68, 52), hl: Pt(39, 70), hr: Pt(53, 70), hipl: Pt(40, 72), hipr: Pt(52, 72), kl: Pt(42, 98), kr: Pt(55, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "hipCR": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(32, 52), er: Pt(74, 52), hl: Pt(47, 70), hr: Pt(61, 70), hipl: Pt(48, 72), hipr: Pt(60, 72), kl: Pt(45, 98), kr: Pt(58, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "pushIn": Pose(head: Pt(50, 22), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(22, 46), er: Pt(78, 46), hl: Pt(33, 38), hr: Pt(67, 38), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "pushOut": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(30, 38), er: Pt(70, 38), hl: Pt(34, 36), hr: Pt(66, 36), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "punchL": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(50, 38), er: Pt(64, 46), hl: Pt(67, 36), hr: Pt(60, 33), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "punchR": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(36, 46), er: Pt(50, 38), hl: Pt(40, 33), hr: Pt(33, 36), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 98), fl: Pt(44, 124), fr: Pt(56, 124)),
        "kickL": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(30, 48), er: Pt(68, 52), hl: Pt(36, 60), hr: Pt(64, 66), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 100), kr: Pt(56, 98), fl: Pt(32, 90), fr: Pt(56, 124)),
        "kickR": Pose(head: Pt(50, 18), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(32, 52), er: Pt(70, 48), hl: Pt(36, 66), hr: Pt(64, 60), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(56, 100), fl: Pt(44, 124), fr: Pt(68, 90)),
        "crunchL": Pose(head: Pt(48, 20), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(30, 30), er: Pt(53, 70), hl: Pt(36, 14), hr: Pt(64, 58), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(47, 84), kr: Pt(56, 98), fl: Pt(49, 106), fr: Pt(56, 124)),
        "crunchR": Pose(head: Pt(52, 20), neck: Pt(50, 30), sl: Pt(38, 34), sr: Pt(62, 34), el: Pt(47, 70), er: Pt(70, 30), hl: Pt(36, 58), hr: Pt(64, 14), hipl: Pt(44, 72), hipr: Pt(56, 72), kl: Pt(44, 98), kr: Pt(53, 84), fl: Pt(44, 124), fr: Pt(51, 106)),
        "fold": Pose(head: Pt(50, 62), neck: Pt(50, 53), sl: Pt(40, 52), sr: Pt(60, 52), el: Pt(41, 82), er: Pt(59, 82), hl: Pt(44, 112), hr: Pt(56, 112), hipl: Pt(44, 68), hipr: Pt(56, 68), kl: Pt(44, 97), kr: Pt(56, 97), fl: Pt(44, 124), fr: Pt(56, 124)),
    ]
}
