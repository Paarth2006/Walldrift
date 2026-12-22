import AVFoundation
import SwiftUI
import WalldriftCore

struct MenuView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            hero
            automaticToggle
            if model.schedule.mode == .solar { sunTimes }
            phaseButtons
            if let message = model.errorMessage {
                WarningLabel(message: message).font(.callout)
            }
            footer
        }
        .padding(14)
        .frame(width: 320)
        .task { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { await model.refresh() }
        }
    }

    // The wallpaper itself carries the color; everything around it stays neutral.
    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            WallpaperPreview(wallpaper: model.status.active, phase: model.currentPhase)
                .frame(height: 132)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.status.active?.name ?? "Another Wallpaper").font(.headline)
                    Text("It’s \(model.currentPhase.name.lowercased()) now")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.isSwitching {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: model.currentPhase.symbol)
                        .font(.title2)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(model.currentPhase.tint)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private var automaticToggle: some View {
        @Bindable var model = model
        return Toggle(isOn: $model.isAutomatic) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Automatic Switching")
                Text(nextText).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .padding(.horizontal, 4)
    }

    private var nextText: String {
        guard model.isAutomatic else { return "Paused. Your wallpaper won’t change." }
        guard let next = model.next else { return "Nothing scheduled" }
        let time = next.date.formatted(date: .omitted, time: .shortened)
        return "\(model.wallpaper(for: next.phase).name) at \(time)"
    }

    @ViewBuilder private var sunTimes: some View {
        if let day = model.plan.solarDay(for: model.now), let sunrise = day.sunrise, let sunset = day.sunset {
            HStack {
                LabeledContent("Sunrise", value: sunrise.formatted(date: .omitted, time: .shortened))
                Spacer()
                LabeledContent("Sunset", value: sunset.formatted(date: .omitted, time: .shortened))
            }
            .font(.subheadline)
            .monospacedDigit()
            .padding(.horizontal, 4)
        } else {
            Label("Using fixed times until you choose a location in Settings.", systemImage: "location.slash")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    private var phaseButtons: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(Phase.allCases) { PhaseButton(phase: $0) }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Settings…", systemImage: "gearshape") {
                NSApp.activate()
                openSettings()
            }
            .keyboardShortcut(",")
            Spacer()
            Button("Quit", systemImage: "power") { NSApp.terminate(nil) }
                // Quitting mid-switch could leave the settings file and the screen disagreeing.
                .disabled(model.isSwitching)
        }
        .buttonStyle(.glass)
    }
}

/// Switches to one phase's wallpaper. The one showing now is prominent.
private struct PhaseButton: View {
    @Environment(AppModel.self) private var model
    let phase: Phase

    var body: some View {
        let wallpaper = model.wallpaper(for: phase)
        let isActive = model.activePhase == phase
        Group {
            if isActive {
                button.buttonStyle(.glassProminent)
            } else {
                button.buttonStyle(.glass)
            }
        }
        .buttonBorderShape(.roundedRectangle(radius: 14))
        .buttonSizing(.flexible)
        .disabled(model.isSwitching || !model.status.downloaded.contains(wallpaper))
        .help("Switch to \(wallpaper.name)")
        .accessibilityLabel("Switch to \(wallpaper.name)")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var button: some View {
        Button { model.switchManually(to: phase) } label: {
            VStack(spacing: 4) {
                Image(systemName: phase.symbol)
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .frame(height: 22)
                Text(phase.name).font(.caption)
            }
            .padding(.vertical, 6)
        }
    }
}

/// The large preview. Apple's thumbnails are too small for it, so a frame of the video replaces
/// the thumbnail once it's ready.
private struct WallpaperPreview: View {
    private static var frames: [URL: NSImage] = [:]

    @Environment(AppModel.self) private var model
    let wallpaper: Wallpaper?
    let phase: Phase
    @State private var loaded: URL?

    private var video: URL? { wallpaper.flatMap { model.status.videos[$0] } }

    var body: some View {
        WallpaperThumbnail(wallpaper: wallpaper, phase: phase, cornerRadius: 14)
            .overlay {
                if let video, loaded == video, let frame = Self.frames[video] {
                    Color.clear
                        .overlay { Image(nsImage: frame).resizable().scaledToFill() }
                        .clipShape(.rect(cornerRadius: 14))
                        .accessibilityHidden(true)
                }
            }
            .task(id: video) {
                guard let video else { return }
                if Self.frames[video] == nil { Self.frames[video] = await Self.frame(of: video) }
                if !Task.isCancelled { loaded = video }
            }
    }

    private static func frame(of video: URL) async -> NSImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        // Enough for the preview at Retina size, without keeping a 4K frame in memory.
        generator.maximumSize = CGSize(width: 800, height: 800)
        let time = CMTime(seconds: 2, preferredTimescale: 600)
        guard let image = try? await generator.image(at: time).image else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }
}

struct WallpaperThumbnail: View {
    @Environment(AppModel.self) private var model
    let wallpaper: Wallpaper?
    let phase: Phase
    var cornerRadius: CGFloat = 8

    var body: some View {
        Group {
            if let wallpaper, let url = model.status.thumbnails[wallpaper], let image = NSImage(contentsOf: url) {
                Color.clear.overlay { Image(nsImage: image).resizable().scaledToFill() }
            } else {
                Rectangle().fill(phase.tint.gradient)
                    .overlay { Image(systemName: phase.symbol).foregroundStyle(.white) }
            }
        }
        .clipShape(.rect(cornerRadius: cornerRadius))
        .accessibilityHidden(true)
    }
}
