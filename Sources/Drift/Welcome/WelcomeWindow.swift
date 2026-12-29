import AppKit
import DriftCore
import ServiceManagement
import SwiftUI

extension Notification.Name {
    /// The new-timer shortcut opened the launcher (onboarding cheers when you try it).
    static let launcherShortcutUsed = Notification.Name("TemroLauncherShortcutUsed")
    /// The hide/show shortcut was pressed.
    static let widgetShortcutUsed = Notification.Name("TemroWidgetShortcutUsed")
}

/// First launch: five quick steps, each one tried for real. A menu-bar app has
/// no Dock icon and no window, so this is how someone new (and App Review)
/// learns the two shortcuts, breaks and Open at Login. Help… answers the rest.
@MainActor
final class WelcomeWindowController {
    private var window: NSWindow?
    private let settings: AppSettings
    /// Opens the launcher.
    var tryIt: () -> Void = {}
    /// Opens Help.
    var openHelp: () -> Void = {}

    init(settings: AppSettings) {
        self.settings = settings
    }

    func show() {
        if window == nil {
            let view = WelcomeView(
                settings: settings,
                tryIt: { [weak self] in self?.tryIt() },
                close: { [weak self] in self?.window?.close() },
                openHelp: { [weak self] in self?.openHelp() }
            )
            let hosting = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: hosting)
            window.title = "Welcome to \(AppInfo.name)"
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        settings.hasSeenWelcome = true
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct WelcomeView: View {
    @ObservedObject var settings: AppSettings
    let tryIt: () -> Void
    let close: () -> Void
    let openHelp: () -> Void

    @State private var page: Int
    @State private var triedLauncher = false
    @State private var triedHide = false
    @State private var triedHelp = false
    @State private var loginOn = SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval
    @State private var loginNeedsApproval = SMAppService.mainApp.status == .requiresApproval
    @State private var loginError: String?
    @State private var started = Date()

    private static let pageCount = 5

    init(settings: AppSettings, page: Int = 0, tryIt: @escaping () -> Void, close: @escaping () -> Void,
         openHelp: @escaping () -> Void = {}) {
        self.settings = settings
        self.tryIt = tryIt
        self.close = close
        self.openHelp = openHelp
        _page = State(initialValue: max(0, min(page, Self.pageCount - 1)))
    }

    private var newTimerKeys: String { settings.shortcuts[.newTimer]?.display ?? "⌥ Space" }
    private var toggleKeys: String { settings.shortcuts[.toggleWidget]?.display ?? "⌥ T" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topBar
            hero
                .frame(maxWidth: .infinity)
                .frame(height: 196)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.accent.opacity(0.07)))
                .padding(.top, 18)
            words
                .padding(.top, 22)
            Spacer(minLength: 16)
            bottomBar
        }
        .padding(.horizontal, 30)
        .padding(.top, 30)
        .padding(.bottom, 22)
        .frame(width: 560, height: 500)
        .onReceive(NotificationCenter.default.publisher(for: .launcherShortcutUsed)) { _ in
            withAnimation(Theme.quick) { triedLauncher = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .widgetShortcutUsed)) { _ in
            withAnimation(Theme.quick) { triedHide = true }
        }
        .onExitCommand(perform: close)
    }

    // MARK: Pieces

    private var topBar: some View {
        HStack(spacing: 6) {
            ForEach(0..<Self.pageCount, id: \.self) { index in
                Capsule()
                    .fill(index <= page ? Theme.accent : Theme.control)
                    .frame(width: index == page ? 26 : 8, height: 6)
            }
            .animation(Theme.quick, value: page)
            .accessibilityHidden(true)
            Spacer()
            if page < Self.pageCount - 1 {
                Button("Skip", action: close)
                    .buttonStyle(QuietButtonStyle())
            }
        }
        .frame(height: 22)
    }

    @ViewBuilder private var hero: some View {
        switch page {
        case 0:
            VStack(spacing: 16) {
                BigKeys(text: newTimerKeys)
                done(triedLauncher, "That's the launcher. Esc closes it.")
            }
        case 1:
            VStack(spacing: 14) {
                HStack(spacing: 18) {
                    BigKeys(text: toggleKeys)
                    MiniWidget()
                }
                done(triedHide, "Hidden and back. You've got it.")
            }
        case 2:
            HStack(spacing: 24) {
                BreakPicture(exercise: Self.sampleBreak, color: BreakKind.move.color,
                             elapsed: { [started] date in date.timeIntervalSince(started) })
                    .frame(width: 120, height: 150)
                VStack(alignment: .leading, spacing: 8) {
                    SessionChip(symbol: "laptopcomputer", text: "Deep work", time: "50m", tint: Theme.primaryText)
                    SessionChip(symbol: BreakKind.move.symbol, text: "Stretch", time: "5m", tint: BreakKind.move.color)
                    SessionChip(symbol: "envelope", text: "Email", time: "15m", tint: Theme.primaryText)
                }
            }
        case 3:
            VStack(spacing: 16) {
                Image(systemName: "questionmark.circle.fill")
                    .font(.system(size: 48, weight: .regular))
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                if triedHelp {
                    done(true, "That's Help. Ask it anything, in your own words.")
                } else {
                    Button("Open Help") {
                        openHelp()
                        withAnimation(Theme.quick) { triedHelp = true }
                    }
                    .controlSize(.large)
                }
            }
        default:
            VStack(spacing: 14) {
                Image(systemName: "sunrise.fill")
                    .font(.system(size: 44, weight: .regular))
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                Toggle(isOn: Binding(get: { loginOn }, set: setLogin)) {
                    Text("Open \(AppInfo.name) when I log in")
                        .font(.system(size: 14, weight: .semibold))
                }
                .toggleStyle(.switch)
                .controlSize(.large)
                if loginNeedsApproval {
                    Button("Allow in Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                        .buttonStyle(QuietButtonStyle(prominent: true))
                } else if let loginError {
                    Text(loginError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                }
            }
        }
    }

    @ViewBuilder private var words: some View {
        switch page {
        case 0:
            Words(title: "Press \(newTimerKeys). From any app.",
                  detail: "It opens the launcher. Type what you're working on and how long, like “Write the intro 25m”, then press Return. Go on, try it now.")
        case 1:
            Words(title: "\(toggleKeys) tucks your timer away",
                  detail: "Press \(toggleKeys) to hide the timer and again to bring it back. It's Option, not Command. While it's hidden, the time shows in the menu bar.")
        case 2:
            Words(title: "Breaks that get you moving",
                  detail: "Put a break between blocks, like “Deep work 50m, stretch 5m, email 15m”. When it's time, \(AppInfo.name) shows a simple move to do, then gets you back to it.")
        case 3:
            Words(title: "Help is one click away",
                  detail: "Click ? on the widget, or the \(AppInfo.name) icon in the menu bar, then Help…. Ask in your own words, like “how do I add a break”, and it shows you on screen, then lets you try.")
        default:
            Words(title: "Ready when your Mac is",
                  detail: "Keep \(AppInfo.name) running so your timers and plans are always there. The widget waits at the top right; drag it anywhere and it stays there.")
        }
    }

    private var bottomBar: some View {
        HStack {
            if page > 0 {
                Button("Back") { withAnimation(Theme.quick) { page -= 1 } }
                    .keyboardShortcut(.leftArrow, modifiers: [])
            }
            Spacer()
            if page == 0 {
                Button("Open the launcher", action: tryIt)
            }
            if page < Self.pageCount - 1 {
                Button("Next") { withAnimation(Theme.quick) { page += 1 } }
                    .keyboardShortcut(.defaultAction)
                    .tint(Theme.accent)
            } else {
                Button("Start my first timer") {
                    close()
                    tryIt()
                }
                .keyboardShortcut(.defaultAction)
                .tint(Theme.accent)
            }
        }
        .controlSize(.large)
    }

    private func done(_ isDone: Bool, _ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isDone ? "checkmark.circle.fill" : "circle.dotted")
                .foregroundStyle(isDone ? BreakKind.walk.color : Theme.tertiaryText)
                .accessibilityHidden(true)
            Text(isDone ? text : "Try it: press the keys")
                .foregroundStyle(isDone ? Theme.primaryText : Theme.secondaryText)
        }
        .font(.system(size: 12.5, weight: .medium))
        .scaleEffect(isDone ? 1.04 : 1)
        .animation(Theme.quick, value: isDone)
    }

    private func setLogin(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginError = nil
        } catch {
            loginError = "That didn't work. Move \(AppInfo.name) to your Applications folder, then turn it on in Settings."
        }
        let status = SMAppService.mainApp.status
        loginOn = status == .enabled || status == .requiresApproval
        loginNeedsApproval = status == .requiresApproval
    }

    /// The stretch shown on the breaks step: simple and easy to read.
    private static let sampleBreak: BreakExercise =
        BreakCatalog.all.first(where: { $0.slug == "overhead-reach" })
            ?? BreakCatalog.all.first(where: { $0.kind == .move })
            ?? BreakCatalog.all[0]
}

// MARK: - Small parts

private struct Words: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 24, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Large keycaps: "⌥ Space" → [⌥] [Space], "⌥T" → [⌥] [T].
private struct BigKeys: View {
    let text: String

    /// Each modifier symbol is its own key; whatever follows is the last key.
    private var keys: [String] {
        let modifiers: Set<Character> = ["⌃", "⌥", "⇧", "⌘"]
        var out: [String] = []
        var rest = Substring(text)
        while let first = rest.first, modifiers.contains(first) {
            out.append(String(first))
            rest = rest.dropFirst()
        }
        let last = rest.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty { out.append(last) }
        return out
    }

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key)
                    .font(.system(size: 26, weight: .medium, design: .rounded))
                    .foregroundStyle(Theme.primaryText)
                    .padding(.horizontal, key.count > 1 ? 22 : 0)
                    .frame(minWidth: 62, minHeight: 62)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .shadow(color: .black.opacity(0.16), radius: 0, x: 0, y: 3)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Theme.hairline, lineWidth: 1)
                    )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text.replacingOccurrences(of: "⌥", with: "Option "))
    }
}

/// A small timer that hides and comes back, like ⌥T does.
private struct MiniWidget: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.4)) { context in
            let visible = Int(context.date.timeIntervalSinceReferenceDate / 1.4) % 2 == 0
            HStack(spacing: 8) {
                Circle().fill(Theme.accent).frame(width: 7, height: 7)
                Text("Deep work")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.secondaryText)
                Text("24:13")
                    .font(Theme.digits(15))
                    .foregroundStyle(Theme.primaryText)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
            .opacity(visible ? 1 : 0.12)
            .scaleEffect(visible ? 1 : 0.94)
            .animation(.easeInOut(duration: 0.35), value: visible)
        }
        .accessibilityHidden(true)
    }
}

private struct SessionChip: View {
    let symbol: String
    let text: String
    let time: String
    let tint: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 16)
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.primaryText)
            Spacer(minLength: 10)
            Text(time)
                .font(Theme.digits(12.5))
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(.horizontal, 12)
        .frame(width: 180, height: 32)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}
