import AppKit
import Combine
import DriftCore
import Foundation

/// User preferences, persisted to UserDefaults. Deliberately small.
@MainActor
final class AppSettings: ObservableObject {
    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    enum WidgetSize: String, CaseIterable, Identifiable {
        case compact, large
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var scale: CGFloat { self == .compact ? 1 : 1.3 }
    }

    /// How long a finished timer stays in view.
    enum FinishedRetention: String, CaseIterable, Identifiable {
        case untilDismissed, oneMinute, fiveMinutes
        var id: String { rawValue }
        var title: String {
            switch self {
            case .untilDismissed: return "Until dismissed"
            case .oneMinute: return "For 1 minute"
            case .fiveMinutes: return "For 5 minutes"
            }
        }
        var interval: TimeInterval? {
            switch self {
            case .untilDismissed: return nil
            case .oneMinute: return 60
            case .fiveMinutes: return 300
            }
        }
    }

    /// How hard a finished timer tries to get your attention.
    enum CompletionAlert: String, CaseIterable, Identifiable {
        /// Chime repeats every few seconds until you dismiss it (up to 2 min).
        case untilDismissed
        /// One chime.
        case once
        var id: String { rawValue }
        var title: String {
            switch self {
            case .untilDismissed: return "Keep chiming until I dismiss it"
            case .once: return "Chime once"
            }
        }
    }

    /// A task you've timed before, offered under the launcher.
    struct RecentTask: Codable, Equatable, Identifiable {
        var name: String
        var seconds: TimeInterval
        /// A saved session: starting it runs its time blocks.
        var session: Bool?
        var id: String { name.lowercased() }
    }

    /// A named session, saved so it's one click away next time.
    struct SavedSession: Codable, Equatable, Identifiable {
        var name: String
        var steps: [TimeBlock]
        var id: String { name.lowercased() }
        var total: TimeInterval { steps.reduce(0) { $0 + $1.seconds } }
    }

    /// When a session's next time block starts.
    enum BetweenBlocks: String, CaseIterable, Identifiable {
        case rightAway, fiveSeconds, tenSeconds, thirtySeconds, manual
        var id: String { rawValue }
        var title: String {
            switch self {
            case .rightAway: return "Right away"
            case .fiveSeconds: return "After 5 seconds"
            case .tenSeconds: return "After 10 seconds"
            case .thirtySeconds: return "After 30 seconds"
            case .manual: return "When I press Start"
            }
        }
        /// 0: no hand-off card. `.infinity`: wait for Start.
        var delay: TimeInterval {
            switch self {
            case .rightAway: return 0
            case .fiveSeconds: return 5
            case .tenSeconds: return 10
            case .thirtySeconds: return 30
            case .manual: return .infinity
            }
        }
    }

    static let gracePeriods: [TimeInterval] = [0, 300, 600, 900]

    static let defaultPresets: [TimeInterval] = [300, 600, 900, 1_200, 1_500, 1_800, 2_700, 3_600, 7_200]
    private static let oldDefaultPresets: [TimeInterval] = [300, 900, 1_500, 2_700, 3_600]

    private let defaults: UserDefaults

    // Timer
    @Published var defaultDuration: TimeInterval { didSet { set(defaultDuration, "defaultDuration") } }
    @Published var presets: [TimeInterval] { didSet { set(presets, "presets") } }
    @Published var finishedRetention: FinishedRetention { didSet { set(finishedRetention.rawValue, "finishedRetention") } }
    /// Shake the widget when time's up, so it's seen with the sound off.
    @Published var shakeOnFinish: Bool { didSet { set(shakeOnFinish, "shakeOnFinish") } }
    /// The ember look: a fuse on the progress line, a warm last minute, a glowing frame at Time's up.
    @Published var embers: Bool { didSet { set(embers, "embers") } }
    /// The launcher shows just the field; recents and quick starts appear on hover.
    @Published var launcherCompact: Bool { didSet { set(launcherCompact, "launcherCompact") } }

    // Sessions and extra time
    @Published var betweenBlocks: BetweenBlocks { didSet { set(betweenBlocks.rawValue, "betweenBlocks") } }
    /// Off: time blocks can be shortened but not stretched.
    @Published var extraInSessions: Bool { didSet { set(extraInSessions, "extraInSessions") } }
    /// Most extra time any one timer or time block can get. 0 = no limit.
    @Published var gracePeriod: TimeInterval { didSet { set(gracePeriod, "gracePeriod") } }

    // Features you can turn off; each disappears from the widget, menu and launcher.
    @Published var featurePlan: Bool { didSet { set(featurePlan, "featurePlan") } }
    @Published var featureSounds: Bool { didSet { set(featureSounds, "featureSounds") } }
    @Published var featurePomodoro: Bool { didSet { set(featurePomodoro, "featurePomodoro") } }
    @Published var featureVoice: Bool { didSet { set(featureVoice, "featureVoice") } }

    // Appearance
    @Published var appearance: Appearance { didSet { set(appearance.rawValue, "appearance"); applyAppearance() } }
    @Published var widgetSize: WidgetSize { didSet { set(widgetSize.rawValue, "widgetSize") } }
    @Published var widgetOpacity: Double { didSet { set(widgetOpacity, "widgetOpacity") } }

    // Sound
    @Published var completionSound: Bool { didSet { set(completionSound, "completionSound") } }
    @Published var completionAlert: CompletionAlert { didSet { set(completionAlert.rawValue, "completionAlert") } }
    @Published var startSound: Bool { didSet { set(startSound, "startSound") } }
    @Published var soundVolume: Double { didSet { set(soundVolume, "soundVolume2") } }
    @Published var notifications: Bool { didSet { set(notifications, "notifications") } }

    // Focus sound
    @Published var focusSoundEnabled: Bool { didSet { set(focusSoundEnabled, "focusSoundEnabled") } }
    @Published var soundscape: Soundscape { didSet { set(soundscape.rawValue, "soundscape") } }
    @Published var focusVolume: Double { didSet { set(focusVolume, "focusVolume") } }

    // Shortcuts
    @Published var shortcuts: [ShortcutAction: Shortcut] { didSet { saveShortcuts() } }

    // State
    @Published var widgetHidden: Bool { didSet { set(widgetHidden, "widgetHidden") } }
    /// Set once the user opens the composer with the keyboard; the shortcut
    /// hint disappears after that.
    @Published var hasLearnedShortcut: Bool { didSet { set(hasLearnedShortcut, "hasLearnedShortcut") } }
    /// Set once a timer has a task; the launcher's how-to line goes away.
    @Published var hasWrittenTask: Bool { didSet { set(hasWrittenTask, "hasWrittenTask") } }
    /// The first-launch guide has been shown.
    @Published var hasSeenWelcome: Bool { didSet { set(hasSeenWelcome, "hasSeenWelcome") } }
    @Published private(set) var recents: [RecentTask] { didSet { saveRecents() } }
    /// Sessions you chose to save (Save in the widget or the planner).
    @Published private(set) var savedSessions: [SavedSession] { didSet { saveSessions() } }
    /// The blocks of sessions you ran recently, so a recent one starts again
    /// in one click. Automatic, like search history; Clear all empties it.
    @Published private(set) var recentSessions: [SavedSession] { didSet { saveRecentSessions() } }

    // Guided breaks (see Breaks.swift)
    @Published var guidedBreaks: Bool { didSet { set(guidedBreaks, "guidedBreaks") } }
    @Published var breakActivities: [BreakActivity] { didSet { saveBreakActivities() } }
    /// The kinds short Pomodoro breaks (and plain "break" blocks) rotate through.
    @Published var breakShortKinds: [BreakKind] { didSet { set(breakShortKinds.map(\.rawValue), "breakShortKinds") } }
    @Published var breakLongKind: BreakKind { didSet { set(breakLongKind.rawValue, "breakLongKind") } }
    /// Mix the kinds up instead of going in order.
    @Published var breakMix: Bool { didSet { set(breakMix, "breakMix") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaultDuration = defaults.object(forKey: "defaultDuration") as? Double ?? 1_500.0
        let storedPresets = defaults.array(forKey: "presets") as? [Double]
        presets = (storedPresets == nil || storedPresets == Self.oldDefaultPresets) ? Self.defaultPresets : storedPresets!
        finishedRetention = FinishedRetention(rawValue: defaults.string(forKey: "finishedRetention") ?? "") ?? .untilDismissed
        shakeOnFinish = defaults.object(forKey: "shakeOnFinish") as? Bool ?? true
        embers = defaults.object(forKey: "embers") as? Bool ?? true
        launcherCompact = defaults.object(forKey: "launcherCompact") as? Bool ?? false
        betweenBlocks = BetweenBlocks(rawValue: defaults.string(forKey: "betweenBlocks") ?? "") ?? .tenSeconds
        extraInSessions = defaults.object(forKey: "extraInSessions") as? Bool ?? false
        gracePeriod = defaults.object(forKey: "gracePeriod") as? Double ?? 0
        featurePlan = defaults.object(forKey: "featurePlan") as? Bool ?? true
        featureSounds = defaults.object(forKey: "featureSounds") as? Bool ?? true
        featurePomodoro = defaults.object(forKey: "featurePomodoro") as? Bool ?? true
        featureVoice = defaults.object(forKey: "featureVoice") as? Bool ?? true
        appearance = Appearance(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        widgetSize = WidgetSize(rawValue: defaults.string(forKey: "widgetSize") ?? "") ?? .compact
        widgetOpacity = defaults.object(forKey: "widgetOpacity") as? Double ?? 1
        completionSound = defaults.object(forKey: "completionSound") as? Bool ?? true
        completionAlert = CompletionAlert(rawValue: defaults.string(forKey: "completionAlert") ?? "") ?? .untilDismissed
        startSound = defaults.object(forKey: "startSound") as? Bool ?? true
        soundVolume = defaults.object(forKey: "soundVolume2") as? Double ?? 0.85
        notifications = defaults.object(forKey: "notifications") as? Bool ?? true
        focusSoundEnabled = defaults.object(forKey: "focusSoundEnabled") as? Bool ?? false
        soundscape = Soundscape(stored: defaults.string(forKey: "soundscape"))
        focusVolume = defaults.object(forKey: "focusVolume") as? Double ?? 0.35
        widgetHidden = defaults.object(forKey: "widgetHidden") as? Bool ?? false
        hasLearnedShortcut = defaults.object(forKey: "hasLearnedShortcut") as? Bool ?? false
        hasWrittenTask = defaults.object(forKey: "hasWrittenTask") as? Bool ?? false
        hasSeenWelcome = defaults.object(forKey: "hasSeenWelcome") as? Bool ?? false
        if let data = defaults.data(forKey: "recentTasks"),
           let stored = try? JSONDecoder().decode([RecentTask].self, from: data) {
            recents = stored
        } else {
            recents = []
        }
        let storedSaved: [SavedSession] = defaults.data(forKey: "savedSessions")
            .flatMap { try? JSONDecoder().decode([SavedSession].self, from: $0) } ?? []
        let storedRecent: [SavedSession] = defaults.data(forKey: "recentSessions")
            .flatMap { try? JSONDecoder().decode([SavedSession].self, from: $0) } ?? []
        if defaults.bool(forKey: "savedSessionsChosen") {
            savedSessions = storedSaved
            recentSessions = storedRecent
        } else {
            // Earlier versions saved every session by themselves. Those become
            // recents; Saved Sessions starts with only what you save.
            savedSessions = []
            recentSessions = storedSaved
            defaults.set(true, forKey: "savedSessionsChosen")
        }

        guidedBreaks = defaults.object(forKey: "guidedBreaks") as? Bool ?? true
        if let data = defaults.data(forKey: "breakActivities"),
           let stored = try? JSONDecoder().decode([BreakActivity].self, from: data) {
            // The library changes between versions; your own activities and choices carry over.
            breakActivities = BreakActivity.merged(with: stored)
        } else {
            breakActivities = BreakActivity.starters
        }
        let kinds = (defaults.array(forKey: "breakShortKinds") as? [String] ?? []).compactMap(BreakKind.init(rawValue:))
        // Short breaks default to Move (a stretch). Earlier versions rotated
        // four kinds by default; switch those to Move once, keep real choices.
        let oldDefault: [BreakKind] = [.move, .workout, .hydrate, .breathe]
        if kinds.isEmpty || (kinds == oldDefault && !defaults.bool(forKey: "breakKindsChosen")) {
            breakShortKinds = [.move, .hydrate, .breathe]
        } else {
            breakShortKinds = kinds
        }
        defaults.set(true, forKey: "breakKindsChosen")
        breakLongKind = BreakKind(rawValue: defaults.string(forKey: "breakLongKind") ?? "") ?? .walk
        breakMix = defaults.object(forKey: "breakMix") as? Bool ?? true

        var loaded = ShortcutAction.defaults
        if let data = defaults.data(forKey: "shortcuts"),
           let stored = try? JSONDecoder().decode([String: Shortcut].self, from: data) {
            for (key, value) in stored {
                if let action = ShortcutAction(rawValue: key) { loaded[action] = value }
            }
        }
        shortcuts = loaded
    }

    func applyAppearance() {
        switch appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    /// Remembers a named timer so it's one click away next time.
    func remember(task name: String, seconds: TimeInterval) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let rounded = max(60, (seconds / 60).rounded() * 60)
        var list = recents.filter { $0.name.lowercased() != trimmed.lowercased() }
        list.insert(RecentTask(name: trimmed, seconds: rounded), at: 0)
        recents = Array(list.prefix(4))
        if !hasWrittenTask { hasWrittenTask = true }
    }

    /// Puts a session you ran first under Recent, so it's one click away.
    /// It isn't saved: that's Save, in the widget or the planner.
    func remember(session name: String, steps: [TimeBlock]) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, steps.count > 1 else { return }
        let clean = Self.cleanSteps(steps)
        var list = recentSessions.filter { $0.id != trimmed.lowercased() }
        list.insert(SavedSession(name: trimmed, steps: clean), at: 0)
        recentSessions = Array(list.prefix(8))
        var r = recents.filter { $0.id != trimmed.lowercased() }
        r.insert(RecentTask(name: trimmed, seconds: clean.reduce(0) { $0 + $1.seconds }, session: true), at: 0)
        recents = Array(r.prefix(4))
        if !hasWrittenTask { hasWrittenTask = true }
    }

    /// Saved sessions keep their breaks; the activity is picked fresh each run.
    private static func cleanSteps(_ steps: [TimeBlock]) -> [TimeBlock] {
        steps.map { TimeBlock(name: $0.name, seconds: $0.seconds, isBreak: $0.isBreak, breakKind: $0.breakKind) }
    }

    /// Saves a session by name (replacing one with the same name), first in
    /// Saved Sessions in the menu, the launcher and the planner.
    func save(session name: String, steps: [TimeBlock]) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !steps.isEmpty else { return }
        var list = savedSessions.filter { $0.id != trimmed.lowercased() }
        list.insert(SavedSession(name: trimmed, steps: Self.cleanSteps(steps)), at: 0)
        savedSessions = Array(list.prefix(20))
    }

    /// Deletes a saved session. Returns where it was in the list, for Undo.
    @discardableResult
    func unsave(session name: String) -> Int? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let i = savedSessions.firstIndex(where: { $0.id == key }) else { return nil }
        savedSessions.remove(at: i)
        return i
    }

    /// Undo for a deleted saved session: back where it was.
    func restore(saved session: SavedSession, at index: Int) {
        var list = savedSessions.filter { $0.id != session.id }
        list.insert(session, at: min(max(0, index), list.count))
        savedSessions = Array(list.prefix(20))
    }

    /// The saved-session editor's Save changes: new blocks, and a new name if
    /// you renamed it. It keeps its place in the list. If the new name is
    /// another saved session's, this one takes its place.
    func update(saved oldName: String, name: String, steps: [TimeBlock]) {
        let oldKey = oldName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !steps.isEmpty else { return }
        let entry = SavedSession(name: trimmed, steps: Self.cleanSteps(steps))
        var list = savedSessions
        if let i = list.firstIndex(where: { $0.id == oldKey }) {
            list[i] = entry
            list = list.enumerated().filter { $0.offset == i || $0.element.id != entry.id }.map(\.element)
        } else {
            list.removeAll { $0.id == entry.id }
            list.insert(entry, at: 0)
        }
        savedSessions = Array(list.prefix(20))
    }

    func isSaved(session name: String) -> Bool {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return savedSessions.contains { $0.id == key }
    }

    /// True when these blocks are what's saved under this name: the same
    /// names, lengths and breaks, in the same order. Extra time and the break
    /// picked on the day don't count.
    func savedMatches(session name: String, steps: [TimeBlock]) -> Bool {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let saved = savedSessions.first(where: { $0.id == key }) else { return false }
        return TimeBlock.samePlan(saved.steps, steps)
    }

    /// A saved session first, then a recent one, by name.
    func savedSession(named name: String) -> SavedSession? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return savedSessions.first { $0.id == key } ?? recentSessions.first { $0.id == key }
    }

    /// Clear all, like search history. Saved sessions stay.
    func forgetRecents() {
        recents = []
        recentSessions = []
    }

    /// Removes one recent (its × in the launcher).
    func forget(recent id: String) {
        recents.removeAll { $0.id == id }
        recentSessions.removeAll { $0.id == id }
    }

    private func saveRecentSessions() {
        if let data = try? JSONEncoder().encode(recentSessions) {
            defaults.set(data, forKey: "recentSessions")
        }
    }

    private func saveSessions() {
        if let data = try? JSONEncoder().encode(savedSessions) {
            defaults.set(data, forKey: "savedSessions")
        }
    }

    /// Quick lengths for small rows: the everyday ones from your list.
    var quickLengths: [TimeInterval] {
        let common = presets.filter { [300, 600, 900, 1_500, 2_700, 3_600].contains($0) }
        return common.count >= 4 ? common : Array(presets.prefix(6))
    }

    private func saveRecents() {
        if let data = try? JSONEncoder().encode(recents) {
            defaults.set(data, forKey: "recentTasks")
        }
    }

    func resetShortcuts() {
        shortcuts = ShortcutAction.defaults
    }

    private func saveBreakActivities() {
        if let data = try? JSONEncoder().encode(breakActivities) {
            defaults.set(data, forKey: "breakActivities")
        }
    }

    private func set(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
    }

    private func saveShortcuts() {
        let dict = Dictionary(uniqueKeysWithValues: shortcuts.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(dict) {
            defaults.set(data, forKey: "shortcuts")
        }
    }
}
