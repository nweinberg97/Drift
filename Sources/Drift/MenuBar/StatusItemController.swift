import AppKit
import Combine
import SwiftUI
import DriftCore
import ServiceManagement

/// Drift's menu-bar presence.
///
/// The icon is a tiny progress ring for the featured timer. When the widget
/// is hidden, the remaining time appears next to it — so hiding the widget
/// never means losing track.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    struct Actions {
        var newTimer: () -> Void
        var voice: () -> Void
        var toggleWidget: () -> Void
        var openSettings: () -> Void
        var rename: (UUID) -> Void
        var edit: (UUID) -> Void
        /// Opens the block editor; nil for a new block.
        var editBlock: (UUID?) -> Void
        var startSession: (AppSettings.SavedSession) -> Void
        /// A saved session's Edit… and Delete, by name.
        var editSaved: (String) -> Void
        var deleteSaved: (String) -> Void
        var showWidget: () -> Void
        var planToday: () -> Void
        var newRoutine: () -> Void
        var deleteBlock: (UUID) -> Void
        var help: () -> Void
        var breaks: () -> Void
        var unlock: () -> Void
    }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let store: TimerStore
    private let settings: AppSettings
    private let schedule: ScheduleStore
    private let actions: Actions
    private var cancellables = Set<AnyCancellable>()
    private var timerItems: [UUID: NSMenuItem] = [:]
    private var lastIconKey = ""
    private var lastTitle = ""
    /// During a break the menu opens to the break; this flips it to the full menu.
    private var showFullMenu = false

    init(store: TimerStore, settings: AppSettings, schedule: ScheduleStore, actions: Actions) {
        self.store = store
        self.settings = settings
        self.schedule = schedule
        self.actions = actions
        super.init()

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        item.button?.imagePosition = .imageLeading
        item.button?.setAccessibilityLabel(AppInfo.name)
        // Help's "Show me" points here for anything in the menu.
        if let button = item.button { GuideAnchors.shared.register("menubar.icon", view: button) }

        store.$now
            .combineLatest(store.$timers, settings.$widgetHidden)
            .sink { [weak self] _ in
                // Publishers fire before the value lands; read on the next turn.
                DispatchQueue.main.async { self?.refresh() }
            }
            .store(in: &cancellables)
        refresh()
    }

    // MARK: - Status button

    private func refresh() {
        let now = Date()
        let primary = store.primary

        var fraction: Double = 0
        var mode = "idle"
        if let p = primary {
            fraction = 1 - p.progress(at: now)
            mode = p.isFinished ? "done" : (p.isRunning ? "run" : "pause")
        }
        let quantized = (fraction * 48).rounded() / 48
        let key = "\(mode)-\(quantized)"
        if key != lastIconKey {
            lastIconKey = key
            item.button?.image = MenuBarIcon.image(remainingFraction: quantized, mode: mode)
        }

        var title = ""
        if settings.widgetHidden, let p = primary {
            title = p.isFinished ? "Done" : TimeFormatter.clock(p.remaining(at: now))
        }
        if title != lastTitle {
            lastTitle = title
            item.button?.attributedTitle = NSAttributedString(
                string: title.isEmpty ? "" : " " + title,
                attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)]
            )
        }

        if let p = primary {
            let name = p.displayName ?? "Timer"
            item.button?.setAccessibilityValue(p.isFinished ? "\(name) finished" : "\(name), \(TimeFormatter.spoken(p.remaining(at: now).rounded(.up))) left")
        } else {
            item.button?.setAccessibilityValue("No timers")
        }

        updateLiveTimerItems(now: now)
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        timerItems = [:]
        let now = Date()

        // A break is running: open to the break itself, with the full menu a click away.
        let onBreak = store.primary.flatMap { settings.breakNow($0) } != nil
        if onBreak && !showFullMenu {
            addBreakPanel(to: menu)
            return
        }
        if onBreak {
            menu.addItem(tileRow([("Back to the break", "chevron.left", #selector(showBreakPanel(_:)), "See the break you're on")]))
            menu.addItem(.separator())
        }

        // The widget is hidden: the first thing you see is how to get it back.
        if settings.widgetHidden {
            let show = action("Show Timer Widget", #selector(toggleWidget))
            show.image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: nil)
            applyShortcut(.toggleWidget, to: show)
            menu.addItem(show)
            menu.addItem(.separator())
        }

        let ordered = [store.primary].compactMap { $0 } + store.others
        if ordered.isEmpty {
            let empty = NSMenuItem(title: "No timers running", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for timer in ordered {
                let row = NSMenuItem(title: "", action: nil, keyEquivalent: "")
                row.attributedTitle = timerTitle(timer, now: now)
                row.submenu = submenu(for: timer)
                row.image = statusImage(for: timer)
                timerItems[timer.id] = row
                menu.addItem(row)
            }
            if store.timers.contains(where: \.isFinished) {
                menu.addItem(action("Clear Finished", #selector(clearFinished)))
            }
        }

        menu.addItem(.separator())

        // Today's plan.
        if settings.featurePlan && !schedule.blocks.isEmpty {
            let entries = schedule.today()
            let header = NSMenuItem(title: "Today", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            if entries.isEmpty {
                let none = NSMenuItem(title: "Nothing planned today", action: nil, keyEquivalent: "")
                none.isEnabled = false
                none.indentationLevel = 1
                menu.addItem(none)
            }
            for entry in entries {
                let occ = entry.occurrence
                let prefix: String
                switch entry.state {
                case .running: prefix = "Now · "
                case .skipped: prefix = "Skipped · "
                default: prefix = ""
                }
                let row = NSMenuItem(title: "\(occ.name)   \(prefix)\(Schedule.range(startMinute: occ.startMinute, duration: occ.duration))", action: nil, keyEquivalent: "")
                row.indentationLevel = 1
                // Edit, skip, or delete, right from the menu.
                let sub = NSMenu()
                sub.autoenablesItems = false
                let edit = action("Edit…", #selector(editBlock(_:)))
                edit.representedObject = entry.block.id
                sub.addItem(edit)
                let skip = action(entry.state == .skipped ? "Don’t Skip Today" : "Skip Today", #selector(skipBlock(_:)))
                skip.representedObject = entry.block.id
                skip.tag = entry.state == .skipped ? 1 : 0
                sub.addItem(skip)
                sub.addItem(.separator())
                let delete = action(entry.block.isRepeating ? "Delete Routine" : "Delete", #selector(deleteBlock(_:)))
                delete.representedObject = entry.block.id
                sub.addItem(delete)
                row.submenu = sub
                let faded: Bool
                switch entry.state {
                case .done, .passed, .skipped: faded = true
                default: faded = false
                }
                if faded {
                    row.attributedTitle = NSAttributedString(string: row.title, attributes: [.foregroundColor: NSColor.secondaryLabelColor])
                }
                menu.addItem(row)
            }
            menu.addItem(.separator())
        }

        let newItem = action("New Timer…", #selector(newTimer))
        applyShortcut(.newTimer, to: newItem)
        menu.addItem(newItem)
        menu.addItem(quickStartItem())

        // More ways to start, as buttons you can see at once instead of a submenu.
        if let grid = actionGridItem() { menu.addItem(grid) }
        if !settings.savedSessions.isEmpty {
            let saved = NSMenu()
            saved.autoenablesItems = false
            // Each one: start it, change it in the widget, or delete it (with Undo there).
            for session in settings.savedSessions {
                let row = NSMenuItem(title: "\(session.name)   \(session.steps.count) blocks · \(TimeFormatter.compact(session.total))",
                                     action: nil, keyEquivalent: "")
                let sub = NSMenu()
                sub.autoenablesItems = false
                let start = action("Start Now", #selector(startSavedSession(_:)))
                start.representedObject = session.name
                sub.addItem(start)
                let edit = action("Edit…", #selector(editSavedSession(_:)))
                edit.representedObject = session.name
                edit.toolTip = "Rename it or change its blocks, in the widget"
                sub.addItem(edit)
                sub.addItem(.separator())
                let delete = action("Delete", #selector(deleteSavedSession(_:)))
                delete.representedObject = session.name
                delete.toolTip = "You can undo this in the widget for a few seconds"
                sub.addItem(delete)
                row.submenu = sub
                saved.addItem(row)
            }
            let savedItem = NSMenuItem(title: "Saved Sessions", action: nil, keyEquivalent: "")
            savedItem.submenu = saved
            menu.addItem(savedItem)
        }
        if settings.guidedBreaks {
            let breaks = action("Breaks…", #selector(openBreaks))
            breaks.toolTip = "See every break with its picture, and start one now"
            menu.addItem(breaks)
        }

        if settings.featureSounds {
            menu.addItem(.separator())
            let scapes = NSMenuItem(title: "Focus Sound: \(settings.focusSoundEnabled ? settings.soundscape.title : "Off")", action: nil, keyEquivalent: "")
            let scapeMenu = NSMenu()
            let play = action("Play While Timers Run", #selector(toggleFocusSound))
            play.state = settings.focusSoundEnabled ? .on : .off
            play.toolTip = "Plays softly while a timer runs. Pauses during breaks."
            scapeMenu.addItem(play)
            scapeMenu.addItem(.separator())
            for category in Soundscape.Category.allCases {
                if category != Soundscape.Category.allCases.first { scapeMenu.addItem(.separator()) }
                let header = NSMenuItem(title: category.title, action: nil, keyEquivalent: "")
                header.isEnabled = false
                scapeMenu.addItem(header)
                for scape in category.scapes {
                    let s = action(scape.title, #selector(selectSoundscape(_:)))
                    s.representedObject = scape.rawValue
                    s.state = settings.soundscape == scape ? .on : .off
                    s.toolTip = scape.subtitle
                    s.indentationLevel = 1
                    scapeMenu.addItem(s)
                }
            }
            scapeMenu.addItem(.separator())
            scapeMenu.addItem(volumeItem())
            scapes.submenu = scapeMenu
            menu.addItem(scapes)
        }

        menu.addItem(.separator())
        if !settings.widgetHidden {
            let toggle = action("Hide Widget", #selector(toggleWidget))
            applyShortcut(.toggleWidget, to: toggle)
            menu.addItem(toggle)
        }
        if !Purchases.shared.isUnlocked {
            let unlock = action("Unlock \(AppInfo.name)…", #selector(unlock))
            unlock.image = NSImage(systemSymbolName: "lock.open", accessibilityDescription: nil)
            menu.addItem(unlock)
        }
        // One place for help: ask a question, get the steps.
        let help = action("Help…", #selector(openHelp))
        help.toolTip = "Ask how to do anything in \(AppInfo.name)"
        menu.addItem(help)
        let login = action("Open at Login", #selector(toggleLogin))
        let loginStatus = SMAppService.mainApp.status
        login.state = loginStatus == .enabled ? .on : (loginStatus == .requiresApproval ? .mixed : .off)
        login.toolTip = loginStatus == .requiresApproval
            ? "Waiting for you to allow \(AppInfo.name) in System Settings › General › Login Items"
            : "Start \(AppInfo.name) when you log in to your Mac"
        menu.addItem(login)
        let settingsItem = action("Settings…", #selector(openSettings))
        settingsItem.keyEquivalent = ","
        menu.addItem(settingsItem)
        let quit = action("Quit \(AppInfo.name)", #selector(quit))
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    /// Shows the global shortcut beside the item (display only — the hotkey
    /// itself is registered system-wide).
    private func applyShortcut(_ action: ShortcutAction, to item: NSMenuItem) {
        guard let s = settings.shortcuts[action], !s.menuKeyEquivalent.isEmpty else { return }
        item.keyEquivalent = s.menuKeyEquivalent
        item.keyEquivalentModifierMask = s.modifiers
    }

    private func timerTitle(_ timer: DriftTimer, now: Date) -> NSAttributedString {
        let name = timer.displayName ?? TimeFormatter.compact(timer.duration) + " timer"
        let time = timer.isFinished ? "Done" : TimeFormatter.clock(timer.remaining(at: now))
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: 200, options: [:])]
        let s = NSMutableAttributedString(string: "\(name)\t", attributes: [
            .font: NSFont.menuFont(ofSize: 0),
            .paragraphStyle: paragraph,
        ])
        s.append(NSAttributedString(string: time, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium),
            .foregroundColor: timer.isPaused ? NSColor.secondaryLabelColor : NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]))
        return s
    }

    private func statusImage(for timer: DriftTimer) -> NSImage? {
        let name = timer.isFinished ? "checkmark.circle" : (timer.isRunning ? "circle.fill" : "pause.circle")
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        let config = NSImage.SymbolConfiguration(pointSize: 9, weight: .medium)
        return image?.withSymbolConfiguration(config)
    }

    private func submenu(for timer: DriftTimer) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ selector: Selector, enabled: Bool = true) {
            let i = action(title, selector)
            i.representedObject = timer.id
            i.isEnabled = enabled
            menu.addItem(i)
        }
        if timer.isFinished {
            add("Add 5 Minutes", #selector(addFive(_:)))
            add("Restart", #selector(toggleTimer(_:)))
            menu.addItem(.separator())
            add("Dismiss", #selector(removeTimer(_:)))
        } else {
            add(timer.isRunning ? "Pause" : "Resume", #selector(toggleTimer(_:)))
            if timer.isSession {
                add(timer.nextBlock.map { "Next: \($0.name)" } ?? "Finish", #selector(nextBlock(_:)))
            }
            add("Add 5 Minutes", #selector(addFive(_:)), enabled: store.extraLeft(timer) >= 1)
            add("Remove 5 Minutes", #selector(removeFive(_:)), enabled: timer.remaining(at: Date()) > 300)
            add("Change Time…", #selector(editTimer(_:)))
            add("Rename…", #selector(renameTimer(_:)))
            if !timer.isSession { add("Duplicate", #selector(duplicateTimer(_:))) }
            if store.primary?.id != timer.id {
                add("Show in Widget", #selector(featureTimer(_:)))
            }
            menu.addItem(.separator())
            add(timer.isSession ? "End Session" : "Cancel Timer", #selector(removeTimer(_:)))
        }
        return menu
    }

    /// Both rows below share these, so the chips and the buttons line up with
    /// each other and with the menu's own text.
    private static let rowWidth: CGFloat = 300
    private static let inset: CGFloat = 14
    private static let gap: CGFloat = 6

    /// One-tap lengths in a row: 5m 10m 15m 25m 45m 1h, sharing the width evenly.
    private func quickStartItem() -> NSMenuItem {
        let lengths = settings.quickLengths
        let height: CGFloat = 26, n = CGFloat(max(1, lengths.count))
        let cell = (Self.rowWidth - Self.inset * 2 - Self.gap * (n - 1)) / n
        let container = NSView(frame: NSRect(x: 0, y: 0, width: Self.rowWidth, height: height + 8))
        for (i, seconds) in lengths.enumerated() {
            let tile = MenuTile(title: TimeFormatter.compact(seconds), symbol: nil, target: self, action: #selector(startQuick(_:)))
            tile.tag = Int(seconds)
            tile.toolTip = "Start \(TimeFormatter.compact(seconds))"
            tile.setAccessibilityLabel("Start \(TimeFormatter.spoken(seconds))")
            tile.frame = NSRect(x: Self.inset + CGFloat(i) * (cell + Self.gap), y: 4, width: cell, height: height)
            container.addSubview(tile)
        }
        let item = NSMenuItem()
        item.view = container
        return item
    }

    /// Plan a session · New routine · Pomodoro · Voice, two to a row.
    private func actionGridItem() -> NSMenuItem? {
        var entries: [(String, String, Selector, String)] = []
        if settings.featurePlan {
            entries.append(("Plan a session", "calendar.badge.plus", #selector(newBlock(_:)), "Set up a work session for later today"))
            entries.append(("New routine", "repeat", #selector(newRoutine(_:)), "Something you do on set days, like weekdays at 9"))
        }
        if settings.featurePomodoro {
            entries.append(("Pomodoro", "arrow.triangle.2.circlepath", #selector(startPomodoroFromGrid(_:)), "25 min focus, then a 5 min break, on repeat"))
        }
        if settings.featureVoice {
            entries.append(("Voice", "mic", #selector(voiceFromGrid(_:)), "Say what and how long"))
        }
        guard !entries.isEmpty else { return nil }
        let rowHeight: CGFloat = 32
        let rows = (entries.count + 1) / 2
        let cell = (Self.rowWidth - Self.inset * 2 - Self.gap) / 2
        let height = CGFloat(rows) * rowHeight + CGFloat(rows - 1) * Self.gap + 8
        let container = NSView(frame: NSRect(x: 0, y: 0, width: Self.rowWidth, height: height))
        for (i, entry) in entries.enumerated() {
            let tile = MenuTile(title: entry.0, symbol: entry.1, target: self, action: entry.2)
            tile.toolTip = entry.3
            tile.setAccessibilityLabel(entry.0)
            let row = i / 2, col = i % 2
            let y = height - 4 - CGFloat(row + 1) * rowHeight - CGFloat(row) * Self.gap
            tile.frame = NSRect(x: Self.inset + CGFloat(col) * (cell + Self.gap), y: y, width: cell, height: rowHeight)
            container.addSubview(tile)
        }
        let item = NSMenuItem()
        item.view = container
        return item
    }

    // MARK: - Break panel

    private func addBreakPanel(to menu: NSMenu) {
        let host = NSHostingView(rootView: BreakMenuPanel(store: store, settings: settings, width: Self.rowWidth))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let panel = NSMenuItem()
        panel.view = host
        menu.addItem(panel)
        menu.addItem(tileRow([
            ("Done", "checkmark", #selector(breakDone(_:)), "End the break and get back to it"),
            ("Swap", "arrow.left.arrow.right", #selector(breakSwap(_:)), "Something else to do"),
            ("Skip", "forward.end", #selector(breakDone(_:)), "Skip this break"),
        ]))
        menu.addItem(.separator())
        menu.addItem(tileRow([("Show full menu", "list.bullet", #selector(openFullMenu(_:)), "Timers, plans, settings and more")]))
    }

    /// One row of equal-width tiles that act without closing the menu.
    private func tileRow(_ entries: [(String, String, Selector, String)]) -> NSMenuItem {
        let height: CGFloat = 30, n = CGFloat(max(1, entries.count))
        let cell = (Self.rowWidth - Self.inset * 2 - Self.gap * (n - 1)) / n
        let container = NSView(frame: NSRect(x: 0, y: 0, width: Self.rowWidth, height: height + 8))
        for (i, entry) in entries.enumerated() {
            let tile = MenuTile(title: entry.0, symbol: entry.1, target: self, action: entry.2)
            tile.toolTip = entry.3
            tile.setAccessibilityLabel(entry.0)
            tile.frame = NSRect(x: Self.inset + CGFloat(i) * (cell + Self.gap), y: 4, width: cell, height: height)
            container.addSubview(tile)
        }
        let item = NSMenuItem()
        item.view = container
        return item
    }

    /// Rebuilds the open menu in place, after the click that asked for it.
    private func rebuild(from sender: NSView) {
        guard let menu = sender.enclosingMenuItem?.menu else { return }
        DispatchQueue.main.async { [weak self] in self?.menuNeedsUpdate(menu) }
    }

    @objc private func breakDone(_ sender: NSView) {
        sender.enclosingMenuItem?.menu?.cancelTracking()
        if let id = store.primary?.id { store.endBreak(id) }
    }

    @objc private func breakSwap(_ sender: NSView) {
        if let id = store.primary?.id { store.swapBreak(id) }
        rebuild(from: sender)
    }

    @objc private func openFullMenu(_ sender: NSView) {
        showFullMenu = true
        rebuild(from: sender)
    }

    @objc private func showBreakPanel(_ sender: NSView) {
        showFullMenu = false
        rebuild(from: sender)
    }

    func menuDidClose(_ menu: NSMenu) {
        showFullMenu = false
    }

    @objc private func startPomodoroFromGrid(_ sender: NSView) {
        sender.enclosingMenuItem?.menu?.cancelTracking()
        startPomodoro()
        actions.showWidget()
    }

    @objc private func voiceFromGrid(_ sender: NSView) {
        sender.enclosingMenuItem?.menu?.cancelTracking()
        actions.voice()
    }

    @objc private func startQuick(_ sender: NSView) {
        sender.enclosingMenuItem?.menu?.cancelTracking()
        store.create(seconds: TimeInterval(sender.tag))
        actions.showWidget()
    }

    @objc private func startSavedSession(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String,
              let session = settings.savedSessions.first(where: { $0.id == name.lowercased() }) else { return }
        actions.startSession(session)
    }

    @objc private func editSavedSession(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        actions.editSaved(name)
    }

    @objc private func deleteSavedSession(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        actions.deleteSaved(name)
    }

    private func volumeItem() -> NSMenuItem {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 28))
        let low = NSImageView(image: NSImage(systemSymbolName: "speaker.fill", accessibilityDescription: nil) ?? NSImage())
        low.frame = NSRect(x: 18, y: 6, width: 14, height: 16)
        low.contentTintColor = .secondaryLabelColor
        let slider = NSSlider(value: settings.focusVolume, minValue: 0, maxValue: 1, target: self, action: #selector(volumeChanged(_:)))
        slider.frame = NSRect(x: 38, y: 4, width: 148, height: 20)
        slider.isContinuous = true
        slider.controlSize = .small
        slider.setAccessibilityLabel("Focus sound volume")
        container.addSubview(low)
        container.addSubview(slider)
        let item = NSMenuItem()
        item.view = container
        return item
    }

    /// Keeps the countdowns in an open menu ticking.
    private func updateLiveTimerItems(now: Date) {
        guard !timerItems.isEmpty else { return }
        for timer in store.timers {
            timerItems[timer.id]?.attributedTitle = timerTitle(timer, now: now)
        }
    }

    // MARK: - Actions

    @objc private func newTimer() { actions.newTimer() }
    @objc private func newBlock(_ sender: Any?) {
        (sender as? NSView)?.enclosingMenuItem?.menu?.cancelTracking()
        actions.planToday()
    }
    @objc private func newRoutine(_ sender: Any?) {
        (sender as? NSView)?.enclosingMenuItem?.menu?.cancelTracking()
        actions.newRoutine()
    }
    @objc private func skipBlock(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        schedule.skipToday(id, undo: sender.tag == 1)
    }
    @objc private func deleteBlock(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        actions.deleteBlock(id)
    }
    @objc private func openHelp() { actions.help() }
    @objc private func openBreaks() { actions.breaks() }
    @objc private func unlock() { actions.unlock() }
    @objc private func editBlock(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        actions.editBlock(id)
    }
    @objc private func voice() { actions.voice() }
    @objc private func toggleWidget() { actions.toggleWidget() }

    /// Open at login, from the menu. If macOS wants approval first, take the
    /// person straight to Login Items.
    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            actions.openSettings()
            return
        }
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
    @objc private func openSettings() { actions.openSettings() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func clearFinished() { store.removeAllFinished() }
    @objc private func toggleFocusSound() { settings.focusSoundEnabled.toggle() }

    @objc private func startPreset(_ sender: NSMenuItem) {
        guard let seconds = sender.representedObject as? TimeInterval else { return }
        store.create(seconds: seconds)
    }

    @objc private func startPomodoro() {
        store.startPomodoro(focus: CommandParser.defaultPomodoro.focus, rest: CommandParser.defaultPomodoro.rest)
    }

    @objc private func selectSoundscape(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let scape = Soundscape(rawValue: raw) else { return }
        settings.soundscape = scape
    }

    @objc private func volumeChanged(_ sender: NSSlider) {
        settings.focusVolume = sender.doubleValue
    }

    private func id(_ sender: NSMenuItem) -> UUID? { sender.representedObject as? UUID }

    @objc private func toggleTimer(_ sender: NSMenuItem) { if let id = id(sender) { store.toggle(id) } }
    @objc private func addFive(_ sender: NSMenuItem) { if let id = id(sender) { store.adjust(id, by: 300) } }
    @objc private func nextBlock(_ sender: NSMenuItem) { if let id = id(sender) { store.nextBlock(id) } }
    @objc private func removeFive(_ sender: NSMenuItem) { if let id = id(sender) { store.adjust(id, by: -300) } }
    @objc private func duplicateTimer(_ sender: NSMenuItem) { if let id = id(sender) { store.duplicate(id) } }
    @objc private func removeTimer(_ sender: NSMenuItem) { if let id = id(sender) { store.remove(id) } }
    @objc private func featureTimer(_ sender: NSMenuItem) { if let id = id(sender) { store.makePrimary(id) } }
    @objc private func renameTimer(_ sender: NSMenuItem) { if let id = id(sender) { actions.rename(id) } }
    @objc private func editTimer(_ sender: NSMenuItem) { if let id = id(sender) { actions.edit(id) } }
}

/// Template icon: a ring that empties clockwise as time runs out.
enum MenuBarIcon {
    /// The Temro mark in black and white: a faint track, the time arc and the
    /// centre dot. Idle shows the logo's three-quarter arc, so the app is
    /// recognisable with no timer running; a running timer's arc is the time
    /// left. Drawn on whole points at 18×18 so it stays sharp.
    static func image(remainingFraction: Double, mode: String) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let center = NSPoint(x: 9, y: 9)
            let radius: CGFloat = 6.5

            let track = NSBezierPath()
            track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            track.lineWidth = 1.5
            NSColor.black.withAlphaComponent(0.3).setStroke()
            track.stroke()

            let fraction: Double
            switch mode {
            case "idle": fraction = 0.75
            case "done": fraction = 1
            default: fraction = max(0.02, remainingFraction)
            }
            let arc = NSBezierPath()
            if fraction >= 0.999 {
                arc.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            } else {
                arc.appendArc(withCenter: center, radius: radius,
                              startAngle: 90, endAngle: 90 - 360 * fraction, clockwise: true)
            }
            arc.lineWidth = 2.4
            arc.lineCapStyle = .round
            NSColor.black.withAlphaComponent(mode == "pause" ? 0.55 : 1).setStroke()
            arc.stroke()

            let dot: CGFloat = mode == "done" ? 2.4 : 1.7
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: center.x - dot, y: center.y - dot, width: dot * 2, height: dot * 2)).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = AppInfo.name
        return image
    }
}


/// A rounded button for the menu: an optional symbol in a fixed 16-point box,
/// then the label, both centred on the same line. Lengths (no symbol) centre
/// their text. Highlights on hover like a menu item.
final class MenuTile: NSView {
    weak var target: AnyObject?
    var action: Selector?
    private var storedTag = 0
    override var tag: Int {
        get { storedTag }
        set { storedTag = newValue }
    }
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var hovering = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    init(title: String, symbol: String?, target: AnyObject?, action: Selector) {
        self.target = target
        self.action = action
        super.init(frame: .zero)
        label.stringValue = title
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        if let symbol {
            label.font = NSFont.systemFont(ofSize: 13, weight: .medium)
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
            icon.contentTintColor = .labelColor
            icon.imageScaling = .scaleProportionallyDown
            icon.translatesAutoresizingMaskIntoConstraints = false
            addSubview(icon)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
                label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        } else {
            label.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
            label.alignment = .center
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: centerXAnchor),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
                label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 2),
            ])
        }
        setAccessibilityRole(.button)
        setAccessibilityElement(true)
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false; pressed = false }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside, let action { NSApp.sendAction(action, to: target, from: self) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let action else { return false }
        return NSApp.sendAction(action, to: target, from: self)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let base: CGFloat = dark ? 0.10 : 0.06
        let alpha = pressed ? base + 0.10 : hovering ? base + 0.06 : base
        (dark ? NSColor(white: 1, alpha: alpha) : NSColor(white: 0, alpha: alpha)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
    }
}
