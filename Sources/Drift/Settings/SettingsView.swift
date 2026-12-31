import AppKit
import DriftCore
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let settings: AppSettings
    var onRecordingChanged: (Bool) -> Void = { _ in }
    var resetWidgetPosition: () -> Void = {}
    var showPaywall: () -> Void = {}

    init(settings: AppSettings) {
        self.settings = settings
    }

    func show() {
        if window == nil {
            let view = SettingsView(
                settings: settings,
                onRecordingChanged: { [weak self] in self?.onRecordingChanged($0) },
                resetWidgetPosition: { [weak self] in self?.resetWidgetPosition() },
                showPaywall: { [weak self] in self?.showPaywall() }
            )
            let hosting = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: hosting)
            window.title = "\(AppInfo.name) Settings"
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 460, height: 620))
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    let onRecordingChanged: (Bool) -> Void
    let resetWidgetPosition: () -> Void
    var showPaywall: () -> Void = {}
    @ObservedObject private var purchases = Purchases.shared

    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchError: String?
    @State private var needsApproval = SMAppService.mainApp.status == .requiresApproval
    @State private var defaultText = ""

    // Written out because the private state above makes the automatic one
    // file-private (the snapshot run builds this view too).
    init(settings: AppSettings, onRecordingChanged: @escaping (Bool) -> Void, resetWidgetPosition: @escaping () -> Void,
         showPaywall: @escaping () -> Void = {}) {
        self.settings = settings
        self.onRecordingChanged = onRecordingChanged
        self.resetWidgetPosition = resetWidgetPosition
        self.showPaywall = showPaywall
    }

    var body: some View {
        Form {
            if purchases.isAppStoreBuild {
                Section {
                    LabeledContent("Purchase") {
                        Text(purchases.statusLine).foregroundStyle(.secondary)
                    }
                    HStack {
                        switch purchases.access {
                        case .lifetime:
                            EmptyView()
                        default:
                            Button("Unlock \(AppInfo.name)", action: showPaywall)
                        }
                        Button("Restore Purchases") { Task { await purchases.restore() } }
                            .guideAnchor("settings.purchase")
                    }
                    if let message = purchases.message {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Purchase")
                }
            }

            Section {
                Toggle(isOn: $settings.featurePlan) {
                    Text("Plan my day")
                    Text("Scheduled sessions and the Today list")
                }
                .guideAnchor("settings.features")
                Toggle(isOn: $settings.featureSounds) {
                    Text("Focus sounds")
                    Text("Rain, Lo-fi, Hush and more while a timer runs")
                }
                Toggle(isOn: $settings.featurePomodoro) {
                    Text("Pomodoro")
                    Text("Focus and break cycles")
                }
                Toggle(isOn: $settings.featureVoice) {
                    Text("Voice")
                    Text("Press the New timer shortcut twice to talk")
                }
            } header: {
                Text("Features")
            } footer: {
                Text("Turn off what you don’t use and it disappears from the widget, menu bar and launcher. Nothing is deleted; turn it back on any time.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Timer") {
                LabeledContent("Default length") {
                    DurationField(text: $defaultText, placeholder: "25m") { seconds in
                        settings.defaultDuration = seconds
                    }
                }
                .guideAnchor("settings.defaultLength")
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Quick starts")
                        Spacer()
                        Text("Up to 9, shown in the launcher and menu")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    QuickStartChips(presets: $settings.presets)
                }
                .guideAnchor("settings.quickStarts")
                Picker("Keep finished timers", selection: $settings.finishedRetention) {
                    ForEach(AppSettings.FinishedRetention.allCases) { Text($0.title).tag($0) }
                }
                Toggle(isOn: $settings.shakeOnFinish) {
                    Text("Shake the widget when time’s up")
                    Text("Stops the moment you touch it. Handy with your sound off.")
                }
                Toggle(isOn: $settings.embers) {
                    Text("Embers")
                    Text("The progress line burns like a fuse, the last minute warms up, and the widget glows when time’s up.")
                }
            }

            BreakSettingsSection(settings: settings)

            Section {
                Picker("Next time block starts", selection: $settings.betweenBlocks) {
                    ForEach(AppSettings.BetweenBlocks.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Extra time in sessions", isOn: $settings.extraInSessions)
                Picker("Grace period", selection: $settings.gracePeriod) {
                    Text("Off").tag(0.0)
                    Text("5 min").tag(300.0)
                    Text("10 min").tag(600.0)
                    Text("15 min").tag(900.0)
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Sessions and extra time")
            } footer: {
                Text("A session is several time blocks in a row, like “Morning startup: inbox 10m, plan the day 10m”. Grace period caps how much extra time any one timer or time block can get, so a 20-minute task stays close to 20 minutes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Appearance") {
                Picker("Theme", selection: $settings.appearance) {
                    ForEach(AppSettings.Appearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .guideAnchor("settings.appearance")
                Picker("Widget size", selection: $settings.widgetSize) {
                    ForEach(AppSettings.WidgetSize.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Widget opacity") {
                    Slider(value: $settings.widgetOpacity, in: 0.55...1)
                        .frame(maxWidth: 200)
                }
                LabeledContent("Widget position") {
                    Button("Move to Top Left", action: resetWidgetPosition)
                }
                .guideAnchor("settings.widgetPosition")
            }

            Section("Sound") {
                Toggle("Completion chime", isOn: $settings.completionSound)
                    .guideAnchor("settings.sound")
                Picker("When a timer finishes", selection: $settings.completionAlert) {
                    ForEach(AppSettings.CompletionAlert.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!settings.completionSound)
                Toggle("Soft tick when a timer starts", isOn: $settings.startSound)
                LabeledContent("Chime volume") {
                    Slider(value: $settings.soundVolume, in: 0...1)
                        .frame(maxWidth: 200)
                }
                Toggle("Notification when a timer finishes", isOn: $settings.notifications)
            }

            if settings.featureSounds {
            Section {
                Toggle("Play while a timer runs", isOn: $settings.focusSoundEnabled)
                Picker("Sound", selection: $settings.soundscape) {
                    ForEach(Soundscape.Category.allCases) { category in
                        Section(category.title) {
                            ForEach(category.scapes) { Text($0.title).tag($0) }
                        }
                    }
                }
                Text(settings.soundscape.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LabeledContent("Volume") {
                    Slider(value: $settings.focusVolume, in: 0...1)
                        .frame(maxWidth: 200)
                }
            } header: {
                Text("Focus Sound")
            } footer: {
                Text("Made live on your Mac, no downloads. Plays while a timer runs and pauses during Pomodoro breaks.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            }

            Section {
                ForEach(ShortcutAction.allCases) { action in
                    LabeledContent(action.title) {
                        ShortcutRecorder(
                            shortcut: Binding(
                                get: { settings.shortcuts[action] },
                                set: { settings.shortcuts[action] = $0 }
                            ),
                            onRecordingChanged: onRecordingChanged
                        )
                    }
                    .guideAnchor(action == .newTimer ? "settings.shortcuts" : "settings.shortcuts.\(action.rawValue)")
                }
                Button("Restore Defaults") { settings.resetShortcuts() }
            } header: {
                Text("Shortcuts")
            } footer: {
                Text("Work from any app, including full-screen ones. Tip: press New timer twice to talk instead of type. \(AppInfo.name) also responds to drift:// links for Shortcuts, Siri and Raycast.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Open \(AppInfo.name) at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { setLaunchAtLogin($0) }
                ))
                if let launchError {
                    Text(launchError).font(.caption).foregroundStyle(.secondary)
                }
                if needsApproval {
                    HStack {
                        Text("Almost there: allow \(AppInfo.name) in Login Items.")
                            .font(.caption)
                        Spacer()
                        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                            .controlSize(.small)
                    }
                }
            } header: {
                Text("General")
            } footer: {
                Text("\(AppInfo.name) works entirely on your Mac: no sign-up, no network, no analytics. Voice is processed on-device and never recorded.\n\n\(AppInfo.name) \(AppInfo.version) · Built by \(AppInfo.company)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .frame(minHeight: 520)
        .onAppear {
            defaultText = TimeFormatter.compact(settings.defaultDuration)
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchError = nil
        } catch {
            launchError = "That didn't work. Make sure \(AppInfo.name) is in your Applications folder, then try again."
        }
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled || status == .requiresApproval
        needsApproval = status == .requiresApproval
    }
}

/// A text field that accepts any Drift duration ("25", "1h 30m") on Return.
private struct DurationField: View {
    @Binding var text: String
    let placeholder: String
    let commit: (TimeInterval) -> Void
    @State private var invalid = false

    var body: some View {
        // In a Form, a TextField's title shows as a second label; keep it hidden.
        TextField("", text: $text, prompt: Text(placeholder))
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 120)
            .foregroundStyle(invalid ? Color.red : Color.primary)
            .onSubmit {
                if let d = DurationParser.parse(text) {
                    commit(d.seconds)
                    text = TimeFormatter.compact(d.seconds)
                    invalid = false
                } else {
                    invalid = true
                }
            }
    }
}

/// Click, then press a key combination. Esc cancels, Delete clears.
struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut?
    let onRecordingChanged: (Bool) -> Void

    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            Text(recording ? "Type shortcut…" : (shortcut?.display ?? "None"))
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .frame(minWidth: 96)
        }
        .help(recording ? "Press Esc to cancel, Delete to clear" : "Click to record a new shortcut")
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        onRecordingChanged(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch Int(event.keyCode) {
            case 53: // Esc
                stop()
            case 51, 117: // Delete, Forward Delete
                shortcut = nil
                stop()
            default:
                if let s = Shortcut.from(event: event) {
                    shortcut = s
                    stop()
                } else {
                    NSSound.beep()
                }
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording {
            recording = false
            onRecordingChanged(false)
        }
    }
}

/// Quick starts as chips: × removes one, the field at the end adds one
/// ("20m", "1h 30m"), and they stay sorted, shortest first.
private struct QuickStartChips: View {
    @Binding var presets: [TimeInterval]
    @State private var adding = ""
    @State private var invalid = false

    private let columns = [GridItem(.adaptive(minimum: 64), spacing: 6)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
            ForEach(presets, id: \.self) { seconds in
                HStack(spacing: 4) {
                    Text(TimeFormatter.compact(seconds))
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                    Button {
                        if presets.count > 1 { presets.removeAll { $0 == seconds } }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(presets.count <= 1)
                    .help("Remove \(TimeFormatter.compact(seconds))")
                    .accessibilityLabel("Remove \(TimeFormatter.compact(seconds))")
                }
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
            }
            if presets.count < 9 {
                TextField("", text: $adding, prompt: Text("+ Add"))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Capsule().strokeBorder(invalid ? Color.red : Color.primary.opacity(0.15),
                                                       style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                    .onSubmit(add)
                    .help("Type a length like 20m or 1h 30m, then press Return")
            }
        }
    }

    private func add() {
        guard let d = DurationParser.parse(adding), d.seconds >= 60 else { invalid = true; return }
        invalid = false
        adding = ""
        if !presets.contains(d.seconds) { presets = Array((presets + [d.seconds]).sorted().prefix(9)) }
    }
}
