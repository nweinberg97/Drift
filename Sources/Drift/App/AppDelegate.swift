import AppKit
import Carbon
import Combine
import DriftCore

@main
enum DriftMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        #if DEBUG
        // CI renders every widget state to PNGs instead of running normally.
        // Debug builds only: the store build doesn't contain this.
        if let dir = ProcessInfo.processInfo.environment["DRIFT_SNAPSHOT_DIR"] {
            SnapshotRunner.useMidMorningClock()
            let runner = SnapshotRunner(directory: URL(fileURLWithPath: dir))
            app.delegate = runner
            app.setActivationPolicy(.accessory)
            withExtendedLifetime(runner) { app.run() }
            return
        }
        #endif
        let delegate = AppDelegate()
        app.delegate = delegate
        // A menu-bar utility: no Dock icon, no app switcher entry.
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

/// Wires the pieces together. Each component is small and owns one job:
/// TimerStore (state), WidgetController (floating timer), ComposerController
/// (launcher), StatusItemController (menu bar), and the services.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, TimerStoreDelegate {
    private var settings: AppSettings!
    private var store: TimerStore!
    private var schedule: ScheduleStore!
    private var runner: CommandRunner!
    private var widget: WidgetController!
    private var composer: ComposerController!
    private var statusItem: StatusItemController!
    private var settingsWindow: SettingsWindowController!
    private var welcome: WelcomeWindowController!
    private var helpWindow: HelpWindowController!
    private var breaksWindow: BreaksWindowController!
    private let purchases = Purchases.shared
    private var paywall: PaywallWindowController!
    private let voice = VoiceController()
    private let notifications = NotificationService()
    private let chimes = Chimes()
    private let focusSound = FocusSoundPlayer()
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        settings = AppSettings()
        settings.applyAppearance()

        store = TimerStore(settings: settings)
        store.delegate = self

        schedule = ScheduleStore(timers: store, settings: settings)
        runner = CommandRunner(store: store, settings: settings)
        widget = WidgetController(store: store, settings: settings, schedule: schedule)
        composer = ComposerController(runner: runner, settings: settings, voice: voice)
        settingsWindow = SettingsWindowController(settings: settings)
        welcome = WelcomeWindowController(settings: settings)
        helpWindow = HelpWindowController()
        // "Show me" opens the part of Temro each step needs, then circles the control.
        helpWindow.guide.reveal = GuideReveal(
            showWidget: { [weak self] in self?.widget.show() },
            showWidgetControls: { [weak self] in self?.widget.openForGuide() },
            openWidget: { [weak self] in self?.widget.openForGuide() },
            openDial: { [weak self] in self?.widget.openDialForGuide() ?? false },
            openLauncher: { [weak self] in
                guard let self, !self.composer.isOpen else { return }
                self.composer.show()
            },
            openPlanner: { [weak self] in self?.widget.editBlock(nil) },
            openSettings: { [weak self] in self?.settingsWindow.show() },
            openBreaks: { [weak self] in self?.breaksWindow.show() },
            showHelp: { [weak self] in self?.helpWindow.show() },
            hideHelp: { [weak self] in self?.helpWindow.hide() }
        )
        breaksWindow = BreaksWindowController(settings: settings)
        breaksWindow.startBreak = { [weak self] kind, activity, seconds in
            var block = TimeBlock.rest(kind, seconds: seconds)
            block.activity = activity
            self?.store.startSession(name: block.name, steps: [block], remember: false)
            self?.widget.show()
        }
        NotificationCenter.default.addObserver(forName: .showBreaks, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.breaksWindow.show() }
        }
        welcome.tryIt = { [weak self] in self?.composer.show() }
        welcome.openHelp = { [weak self] in self?.helpWindow.show() }
        paywall = PaywallWindowController(purchases: purchases)
        purchases.start()
        settingsWindow.showPaywall = { [weak self] in self?.paywall.show() }

        runner.showWidget = { [weak self] in self?.widget.show() }
        runner.revealTimers = { [weak self] in self?.widget.reveal() }
        runner.hideWidget = { [weak self] in self?.widget.hide() }
        runner.addBlock = { [weak self] spec in
            guard let self else { return }
            let block = self.schedule.add(spec)
            self.widget.confirm(block.id, updated: false)
        }
        // A scheduled block came due: a soft cue, a banner, and the widget in view.
        schedule.onPrompt = { [weak self] occ in
            guard let self else { return }
            if self.settings.completionSound { self.chimes.playPhase(volume: self.settings.soundVolume) }
            self.widget.show()
            self.notifications.postNow(
                title: "\(occ.name) starts now",
                body: "\(Schedule.range(startMinute: occ.startMinute, duration: occ.duration)). Starts by itself in a minute.",
                enabled: self.settings.notifications
            )
        }
        widget.openComposer = { [weak self] in self?.composer.show() }
        composer.onOpen = { [weak self] in self?.widget.stepAside(true) }
        composer.onClose = { [weak self] in self?.widget.stepAside(false) }
        widget.openHelp = { [weak self] in self?.helpWindow.show() }
        composer.openPlanner = { [weak self] routine in self?.widget.editBlock(nil, routine: routine) }
        composer.openPlan = { [weak self] name, length in self?.widget.planNew(name: name, duration: length) }
        runner.openRoutine = { [weak self] intent in self?.widget.planRoutine(intent) }
        widget.openVoice = { [weak self] in self?.composer.show(listening: true) }
        widget.acknowledge = { [weak self] in self?.stopAlert() }
        chimes.onRingingEnded = { [weak self] in self?.widget.ui.alerting = false }
        // Stop chiming once nothing finished is left (dismissed, snoozed, restarted).
        store.$timers
            .map { $0.contains(where: \.isFinished) }
            .removeDuplicates()
            .sink { [weak self] anyFinished in
                if !anyFinished { DispatchQueue.main.async { self?.stopAlert() } }
            }
            .store(in: &cancellables)
        notifications.onActivate = { [weak self] in self?.widget.reveal() }
        settingsWindow.onRecordingChanged = { [weak self] recording in
            // Release global hotkeys while recording so the recorder can see them.
            if recording { HotKeyCenter.shared.unregisterAll() } else { self?.registerHotKeys() }
        }
        settingsWindow.resetWidgetPosition = { [weak self] in
            self?.widget.moveToDefaultPosition()
            self?.widget.show()
        }

        statusItem = StatusItemController(store: store, settings: settings, schedule: schedule, actions: .init(
            newTimer: { [weak self] in self?.composer.show() },
            voice: { [weak self] in self?.composer.show(listening: true) },
            toggleWidget: { [weak self] in self?.widget.toggle() },
            openSettings: { [weak self] in self?.settingsWindow.show() },
            rename: { [weak self] id in self?.beginEditing(id, rename: true) },
            edit: { [weak self] id in self?.beginEditing(id, rename: false) },
            editBlock: { [weak self] id in self?.widget.editBlock(id) },
            startSession: { [weak self] saved in
                self?.store.startSession(name: saved.name, steps: saved.steps)
                self?.widget.show()
            },
            editSaved: { [weak self] name in self?.widget.editSaved(name) },
            deleteSaved: { [weak self] name in self?.widget.deleteSaved(name) },
            showWidget: { [weak self] in self?.widget.show() },
            planToday: { [weak self] in self?.widget.editBlock(nil, routine: false) },
            newRoutine: { [weak self] in self?.widget.editBlock(nil, routine: true) },
            deleteBlock: { [weak self] id in self?.widget.deleteBlock(id) },
            help: { [weak self] in self?.helpWindow.show() },
            breaks: { [weak self] in self?.breaksWindow.show() },
            unlock: { [weak self] in self?.paywall.show() }
        ))

        registerHotKeys()
        settings.$shortcuts
            .dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.registerHotKeys() } }
            .store(in: &cancellables)

        Publishers.CombineLatest4(settings.$focusSoundEnabled, settings.$soundscape, settings.$focusVolume, settings.$featureSounds)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.syncFocusSound() } }
            .store(in: &cancellables)
        // Picking a sound (or switching it on) with no timer running plays a
        // short preview, so you hear what you chose.
        Publishers.Merge(settings.$soundscape.dropFirst().map { _ in true },
                         settings.$focusSoundEnabled.dropFirst().filter { $0 })
            .sink { [weak self] _ in DispatchQueue.main.async { self?.previewFocusSound() } }
            .store(in: &cancellables)
        // After sleep the audio output may have changed under us.
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    self?.focusSound.restartIfStopped()
                    self?.syncFocusSound()
                }
            }
            .store(in: &cancellables)
        settings.$betweenBlocks
            .dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.syncNotifications() } }
            .store(in: &cancellables)
        settings.$notifications
            .dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.syncNotifications() } }
            .store(in: &cancellables)

        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleURL(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )

        // First launch: show where everything is. After that, with nothing
        // running, Temro opens on the launcher alone, ready to talk or type;
        // the widget comes in when the launcher closes. With something
        // running, the widget shows, so it's clear the app is running.
        settings.widgetHidden = false
        if !settings.hasSeenWelcome {
            widget.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.welcome.show() }
        } else if store.timers.isEmpty, schedule.prompt == nil {
            widget.waitForLauncher()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.composer.show() }
        } else {
            widget.show()
        }
        syncNotifications()
        syncFocusSound()
    }

    /// Opening Drift again (Finder, Spotlight, Launchpad) brings the widget back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        widget.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotKeyCenter.shared.unregisterAll()
    }

    // MARK: - Hotkeys

    private func registerHotKeys() {
        let center = HotKeyCenter.shared
        center.unregisterAll()
        for action in ShortcutAction.allCases {
            guard let shortcut = settings.shortcuts[action] else { continue }
            let ok = center.register(id: action.hotKeyID, shortcut: shortcut) { [weak self] in
                self?.perform(action)
            }
            if !ok { NSLog("Drift: \(shortcut.display) is already in use by another app.") }
        }
    }

    private func perform(_ action: ShortcutAction) {
        switch action {
        case .newTimer:
            settings.hasLearnedShortcut = true
            // Once to type, twice to talk.
            if composer.isOpen {
                composer.shortcutPressedAgain()
            } else {
                composer.show()
                NotificationCenter.default.post(name: .launcherShortcutUsed, object: nil)
            }
        case .toggleWidget:
            widget.toggle()
            NotificationCenter.default.post(name: .widgetShortcutUsed, object: nil)
        case .voice:
            composer.show(listening: settings.featureVoice)
        }
    }

    private func beginEditing(_ id: UUID, rename: Bool) {
        if rename { widget.beginRename(id) } else { widget.openDial(id) }
    }

    // MARK: - TimerStoreDelegate

    func timerStore(_ store: TimerStore, didStart timer: DriftTimer) {
        // Nothing bought yet (App Store build only): take the timer back
        // and show the one screen that explains the plans.
        guard purchases.isUnlocked else {
            let id = timer.id
            DispatchQueue.main.async { [weak self] in
                self?.store.remove(id)
                self?.paywall.show()
            }
            return
        }
        if settings.startSound { chimes.playStart(volume: settings.soundVolume) }
        if settings.notifications { notifications.requestAuthorizationIfNeeded() }
    }

    func timerStore(_ store: TimerStore, didFinishBlock finished: String, in timer: DriftTimer, late: Bool) {
        guard !late else { return }
        // Block to block: a soft cue (a different one when a break starts), and
        // the widget in view for the hand-off card.
        if settings.completionSound {
            if timer.currentBlock?.isBreak == true {
                chimes.playBreak(volume: settings.soundVolume)
            } else {
                chimes.playPhase(volume: settings.soundVolume)
            }
        }
        if settings.widgetHidden || timer.isWaiting { widget.show() }
    }

    func timerStore(_ store: TimerStore, didFinish timer: DriftTimer, late: Bool) {
        guard !late else { return }
        if timer.pomodoro != nil {
            // Focus → break: a soft falling cue. Break → focus: the rising "back to work" one.
            if settings.completionSound {
                if timer.pomodoro?.phase == .focus {
                    chimes.playBreak(volume: settings.soundVolume)
                } else {
                    chimes.playPhase(volume: settings.soundVolume)
                }
            }
            if settings.widgetHidden { widget.show() }
            return
        }
        let persistent = settings.completionSound && settings.completionAlert == .untilDismissed
        widget.presentFinished(timer.id, alerting: persistent, shake: settings.shakeOnFinish)
        ReviewPrompt.timerFinished()
        guard settings.completionSound else { return }
        if persistent {
            chimes.startRinging(volume: settings.soundVolume)
        } else {
            chimes.playComplete(volume: settings.soundVolume)
        }
    }

    /// The user has seen the finished timer: stop chiming and pulsing.
    private func stopAlert() {
        chimes.stopRinging()
        widget.ui.alerting = false
        widget.stopShake()
    }

    func timerStoreScheduleDidChange(_ store: TimerStore) {
        syncNotifications()
        syncFocusSound()
    }

    private func syncNotifications() {
        notifications.sync(timers: store.timers, enabled: settings.notifications, handoff: settings.betweenBlocks.delay)
    }

    /// Until when a sound picked with no timer running keeps playing.
    private var previewUntil: Date?

    private var focusing: Bool {
        store.timers.contains { $0.isRunning && $0.pomodoro?.isBreak != true }
    }

    private func previewFocusSound() {
        guard settings.featureSounds, settings.focusSoundEnabled, !focusing else { return }
        let until = Date().addingTimeInterval(6)
        previewUntil = until
        syncFocusSound()
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.1) { [weak self] in
            guard let self, self.previewUntil == until else { return }
            self.previewUntil = nil
            self.syncFocusSound()
        }
    }

    /// Focus sound plays while any timer runs — except during Pomodoro breaks —
    /// and for a few seconds as a preview when you pick one.
    private func syncFocusSound() {
        let previewing = previewUntil.map { $0 > Date() } ?? false
        focusSound.update(
            shouldPlay: settings.featureSounds && settings.focusSoundEnabled && (focusing || previewing),
            soundscape: settings.soundscape,
            volume: settings.focusVolume
        )
    }

    // MARK: - temro:// URLs (drift:// still works)

    /// Automation entry point for Shortcuts, Siri ("Hey Siri, focus for
    /// 25 minutes" via a Shortcut), Raycast, Alfred, or Terminal:
    ///
    ///   temro://start?duration=25m&name=Writing
    ///   temro://run?q=45%20minutes%20writing
    ///   temro://new · temro://voice · temro://show · temro://hide · temro://toggle
    ///
    /// Any web page can try to open a custom URL, so links are limited to
    /// harmless actions: they can start, show, pause, resume or extend timers,
    /// but never cancel or shorten one.
    @objc private func handleURL(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let components = URLComponents(string: string),
              ["temro", "drift"].contains(components.scheme?.lowercased() ?? "")
        else { return }

        let host = (components.host ?? "").lowercased()
        let query = Dictionary(
            (components.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") },
            uniquingKeysWith: { first, _ in first }
        )
        let pathArgument = components.path
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .removingPercentEncoding ?? ""

        switch host {
        case "new", "composer":
            composer.show()
        case "voice", "listen":
            composer.show(listening: true)
        case "show":
            widget.reveal()
        case "hide":
            widget.hide()
        case "toggle":
            widget.toggle()
        case "start":
            let text = [query["duration"] ?? query["d"] ?? pathArgument, query["name"] ?? ""]
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if let parsed = DurationParser.parse(text) {
                runner.run(.start(seconds: parsed.seconds, name: query["name"].flatMap { $0.isEmpty ? nil : $0 } ?? parsed.label))
            } else {
                runner.run("")
            }
        case "run", "command":
            let text = query["q"] ?? query["text"] ?? pathArgument
            guard let command = CommandParser.parse(text) else { composer.show(); return }
            switch command {
            case .cancel:
                return
            case let .adjust(delta, _) where delta < 0:
                return
            default:
                runner.run(command)
            }
        default:
            composer.show()
        }
    }
}
