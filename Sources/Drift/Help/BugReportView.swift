import AppKit
import DriftCore
import SwiftUI
import UniformTypeIdentifiers

/// Opens the finished report as a draft in the person's mail app. They read
/// it and press Send themselves; Temro keeps nothing.
@MainActor
enum BugReportMailer {
    static var version: String {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String else { return "development build" }
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    static var system: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// True if a draft opened.
    static func openDraft(_ report: BugReport, screenshot: URL?) -> Bool {
        let body = report.body(app: AppInfo.name, version: version, system: system)
        if let service = NSSharingService(named: .composeEmail) {
            var items: [Any] = [body]
            if let screenshot { items.append(screenshot) }
            if service.canPerform(withItems: items) {
                service.subject = report.subject(app: AppInfo.name)
                service.recipients = BugReport.recipient.map { [$0] } ?? []
                service.perform(withItems: items)
                return true
            }
        }
        // No mail app that takes attachments: a plain draft, without the picture.
        guard let url = report.mailto(app: AppInfo.name, version: version, system: system) else { return false }
        return NSWorkspace.shared.open(url)
    }
}

/// Report a bug: pick the part, say what happened, add a screenshot, check
/// the email, open it as a draft.
@MainActor
struct BugReportPage: View {
    @ObservedObject var model: HelpModel
    @FocusState private var focused: Bool

    private var report: BugReport { model.report }

    var body: some View {
        if model.reportOpened {
            opened
        } else {
            form
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Tell us what went wrong. \(AppInfo.name) writes it up as a short email, and you send it from your own mail app.")
                .font(.system(size: 13.5))
                .fixedSize(horizontal: false, vertical: true)

            section(1, "What isn't working?") {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(BugReport.Area.allCases) { area in
                        Button { model.report.area = area } label: {
                            HStack(spacing: 7) {
                                Image(systemName: area.symbol)
                                    .font(.system(size: 12, weight: .medium))
                                    .frame(width: 16)
                                Text(area.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(report.area == area ? Color.white : Theme.primaryText)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(report.area == area ? Theme.accent : Theme.control))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(report.area == area ? .isSelected : [])
                    }
                }
            }

            section(2, "What happened?") {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $model.report.happened)
                        .font(.system(size: 13))
                        .scrollContentBackground(.hidden)
                        .focused($focused)
                        .frame(height: 74)
                        .accessibilityLabel("What happened")
                    if report.happened.isEmpty {
                        Text("Like: I paused a timer and the clock kept going")
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.control))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(focused ? Theme.accent.opacity(0.55) : Theme.hairline, lineWidth: 1))
                TextField("", text: $model.report.expected, prompt: Text("What did you expect? (optional)"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                Picker("How often?", selection: $model.report.frequency) {
                    ForEach(BugReport.Frequency.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .font(.system(size: 12))
            }

            section(3, "Add a screenshot (optional)") {
                if let url = model.screenshot {
                    HStack(spacing: 10) {
                        if let image = NSImage(contentsOf: url) {
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 64, height: 44)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .accessibilityHidden(true)
                        }
                        Text(url.lastPathComponent)
                            .font(.system(size: 12.5))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Remove") { model.setScreenshot(nil) }
                            .buttonStyle(QuietButtonStyle())
                    }
                } else {
                    HStack(spacing: 10) {
                        Button("Choose a screenshot…") { chooseScreenshot() }
                            .buttonStyle(PillButtonStyle())
                        Text("Take one with ⇧⌘4. It lands on your Desktop.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            section(4, "Check your email") {
                preview
            }

            Button {
                if BugReportMailer.openDraft(model.report, screenshot: model.screenshot) {
                    model.finishReport()
                }
            } label: {
                Label("Open email draft", systemImage: "envelope")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PillButtonStyle(prominent: true))
            .disabled(!report.isReady)
            .guideAnchor("help.reportSend")
            Text(report.isReady
                 ? "Opens in your mail app. Nothing is sent until you press Send, and \(AppInfo.name) doesn't keep a copy."
                 : "Pick what isn't working and say what happened to continue.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The email exactly as it will open.
    private var preview: some View {
        VStack(alignment: .leading, spacing: 4) {
            row("To", BugReport.recipient ?? BugReport.recipientPlaceholder)
            row("Subject", report.subject(app: AppInfo.name))
            Divider().padding(.vertical, 4)
            Text(report.body(app: AppInfo.name, version: BugReportMailer.version, system: BugReportMailer.system))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.control.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Email preview")
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .leading)
            Text(value)
                .font(.system(size: 12))
                .foregroundStyle(Theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var opened: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Your email draft is open", systemImage: "checkmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text("Look it over in your mail app and press Send when you're ready. \(AppInfo.name) has cleared the form and kept nothing.")
                .font(.system(size: 13.5))
                .fixedSize(horizontal: false, vertical: true)
            Button("Back to Help") { model.home() }
                .buttonStyle(PillButtonStyle())
        }
    }

    private func section<Content: View>(_ n: Int, _ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Text("\(n)")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Theme.accent.opacity(0.14)))
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .accessibilityElement(children: .combine)
            content()
        }
    }

    private func chooseScreenshot() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a screenshot to attach"
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        if panel.runModal() == .OK, let url = panel.url {
            model.setScreenshot(url)
        }
    }
}
