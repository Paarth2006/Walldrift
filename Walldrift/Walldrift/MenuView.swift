import SwiftUI
import WalldriftCore

struct MenuView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 14) {
            header

            Toggle(isOn: $model.isAutomatic) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Automatic Switching")
                    Text(nextText).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)

            if model.schedule.mode == .solar { sunTimes }

            phaseButtons

            if let message = model.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            HStack {
                Button("Settings…", systemImage: "gearshape") {
                    NSApp.activate()
                    openSettings()
                }
                Spacer()
                Button("Quit", systemImage: "power") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(16)
        .frame(width: 320)
        .task { await model.refresh() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            WallpaperThumbnail(wallpaper: model.status.active, phase: model.currentPhase)
                .frame(width: 80, height: 50)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.status.active?.name ?? "Another Wallpaper").font(.headline)
                Label("\(model.currentPhase.name) now", systemImage: model.currentPhase.symbol)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.isSwitching { ProgressView().controlSize(.small) }
        }
    }

    private var nextText: String {
        guard model.isAutomatic else { return "Paused. Your wallpaper won’t change." }
        guard let next = model.next else { return "Nothing scheduled" }
        let time = next.date.formatted(date: .omitted, time: .shortened)
        return "Next: \(model.wallpaper(for: next.phase).name) at \(time)"
    }

    @ViewBuilder private var sunTimes: some View {
        if let day = model.plan.solarDay(for: model.now), let sunrise = day.sunrise, let sunset = day.sunset {
            HStack {
                Label(sunrise.formatted(date: .omitted, time: .shortened), systemImage: "sunrise")
                    .accessibilityLabel("Sunrise \(sunrise.formatted(date: .omitted, time: .shortened))")
                Spacer()
                Label(sunset.formatted(date: .omitted, time: .shortened), systemImage: "sunset")
                    .accessibilityLabel("Sunset \(sunset.formatted(date: .omitted, time: .shortened))")
            }
            .font(.callout)
        } else {
            Label("Choose a location in Settings. Using fixed times until then.", systemImage: "location.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var phaseButtons: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Switch Now").font(.caption).foregroundStyle(.secondary)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(Phase.allCases) { phase in
                        Button { model.switchManually(to: phase) } label: {
                            VStack(spacing: 4) {
                                Image(systemName: phase.symbol).font(.title3).frame(height: 20)
                                Text(phase.name).font(.caption)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(glass(for: phase), in: .rect(cornerRadius: 12))
                        .help("Switch to \(model.wallpaper(for: phase).name)")
                        .disabled(model.isSwitching || !model.status.downloaded.contains(model.wallpaper(for: phase)))
                    }
                }
            }
        }
    }

    private func glass(for phase: Phase) -> Glass {
        model.status.active == model.wallpaper(for: phase)
            ? .regular.tint(phase.tint.opacity(0.35)).interactive()
            : .regular.interactive()
    }
}

struct WallpaperThumbnail: View {
    @Environment(AppModel.self) private var model
    let wallpaper: Wallpaper?
    let phase: Phase

    var body: some View {
        Group {
            if let wallpaper, let url = model.status.thumbnails[wallpaper], let image = NSImage(contentsOf: url) {
                Color.clear.overlay { Image(nsImage: image).resizable().scaledToFill() }
            } else {
                LinearGradient(colors: [phase.tint, phase.tint.opacity(0.5)], startPoint: .top, endPoint: .bottom)
                    .overlay { Image(systemName: phase.symbol).foregroundStyle(.white) }
            }
        }
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}
