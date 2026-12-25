import DriftCore
import SwiftUI

/// What the menu bar opens to while a break runs: the moving picture to
/// follow, the step to do now, and how long is left. Done, Swap, Skip and
/// "Show full menu" sit under it as menu tiles (see StatusItemController).
struct BreakMenuPanel: View {
    @ObservedObject var store: TimerStore
    @ObservedObject var settings: AppSettings
    let width: CGFloat

    var body: some View {
        Group {
            if let timer = store.primary, let now = settings.breakNow(timer) {
                content(timer, now)
            } else {
                Text("The break is over.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .padding(14)
            }
        }
        .frame(width: width, alignment: .leading)
    }

    @ViewBuilder
    private func content(_ timer: DriftTimer, _ now: BreakNow) -> some View {
        let kind = now.kind
        let left = timer.remaining(at: store.now)
        let elapsed = max(0, timer.duration - left)
        let progress = timer.duration > 0 ? max(0, min(1, elapsed / timer.duration)) : 0
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(kind.color)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(kind.color.opacity(0.16)))
                Text("\(kind.title) break")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(kind.color)
                Spacer(minLength: 6)
                Text(TimeFormatter.clock(left))
                    .font(.system(size: 18, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Theme.primaryText)
            }

            if let exercise = BreakCatalog.find(kind: kind, name: now.activity.name) {
                let activityName = now.activity.name
                let pictureTime: (Date) -> Double = { [store] date in
                    let clock = store.activityClock(timer, activity: activityName, at: date)
                    return exercise.pictureTime(elapsed: clock.elapsed, length: clock.length)
                }
                BreakPicture(exercise: exercise, color: kind.color, elapsed: pictureTime)
                    .frame(maxWidth: .infinity)
                    .frame(height: 176)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(kind.color.opacity(0.09)))
                    .padding(.top, 10)
                Text(exercise.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                    .padding(.top, 10)
                Text(exercise.why)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                Text(breakCue(exercise, at: pictureTime(store.now))?.cue.text ?? "")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(kind.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            } else {
                Text(now.activity.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                    .padding(.top, 10)
                if !now.activity.detail.isEmpty {
                    Text(now.activity.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.control)
                    Capsule().fill(kind.color).frame(width: geo.size.width * progress)
                }
            }
            .frame(height: 3)
            .padding(.top, 10)

            if BreakCatalog.isExercise(kind) {
                Text("Ideas, not medical advice. Go at your own pace and stop if it hurts.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(kind.title) break: \(now.activity.name). \(TimeFormatter.spoken(left)) left.")
    }
}
