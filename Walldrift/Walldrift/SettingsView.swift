import SwiftUI
import WalldriftCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TabView {
            Tab("Schedule", systemImage: "clock") { ScheduleTab() }
            Tab("Wallpapers", systemImage: "photo.on.rectangle") { WallpapersTab() }
            Tab("General", systemImage: "gearshape") { GeneralTab() }
        }
        .frame(width: 520, height: 600)
        .task { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refresh() }
        }
    }
}

struct ScheduleTab: View {
    @Environment(AppModel.self) private var model
    @State private var city = ""
    @State private var matches: [Place] = []

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("Switch by", selection: $model.schedule.mode) {
                    Text("Sunrise & Sunset").tag(ScheduleMode.solar)
                    Text("Fixed Times").tag(ScheduleMode.fixed)
                }
                .pickerStyle(.segmented)
            }
            if model.schedule.mode == .solar {
                locationSection
                sunSection
                offsetSection
            } else {
                fixedSection
            }
            ErrorSection()
        }
        .formStyle(.grouped)
    }

    private var locationSection: some View {
        Section("Location") {
            LabeledContent("Using") {
                Text(model.schedule.place?.name ?? "Not set")
            }
            HStack {
                TextField("City", text: $city, prompt: Text("Enter a city"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(search)
                Button("Find", action: search)
                    .disabled(city.trimmingCharacters(in: .whitespaces).isEmpty || model.isLocating)
            }
            ForEach(matches, id: \.self) { place in
                Button(place.name, systemImage: "mappin") { choose(place) }
                    .buttonStyle(.link)
            }
            HStack {
                Button("Use Current Location", systemImage: "location") { model.useCurrentLocation() }
                    .disabled(model.isLocating)
                if model.isLocating { ProgressView().controlSize(.small) }
            }
            if model.locationBlocked {
                WarningLabel(message: "Location access is off, so your last known place is used.")
            }
        }
    }

    @ViewBuilder private var sunSection: some View {
        if let day = model.plan.solarDay(for: model.now) {
            Section("Sun Today") {
                sunRow("Sunrise", day.sunrise)
                sunRow("Solar noon", day.solarNoon)
                sunRow("Sunset", day.sunset)
                sunRow("Civil dusk", day.civilDusk)
                sunRow("Nautical dusk", day.nauticalDusk)
            }
        }
    }

    private func sunRow(_ title: String, _ date: Date?) -> some View {
        LabeledContent(title, value: date?.formatted(date: .omitted, time: .shortened) ?? "None today")
    }

    private var offsetSection: some View {
        Section {
            ForEach(model.plan.transitions(on: model.now), id: \.phase) { transition in
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent {
                        Text(transition.date.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                    } label: {
                        PhaseLabel(phase: transition.phase)
                    }
                    Slider(value: offset(transition.phase), in: -180...180) {
                        Text("\(transition.phase.name) offset")
                    }
                    .labelsHidden()
                    .accessibilityValue(offsetText(transition.phase))
                    Text(offsetText(transition.phase)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Button("Reset Offsets") { model.schedule.solarOffsets = ScheduleSettings.defaultSolarOffsets }
        } header: {
            Text("Today’s Switches")
        } footer: {
            VStack(alignment: .leading) {
                if model.plan.usesFixedFallback(on: model.now) {
                    Text(model.schedule.place == nil
                         ? "Fixed times are used until you choose a location."
                         : "The sun doesn’t rise and set here today, so fixed times are used.")
                }
                orderWarning
            }
        }
    }

    private var fixedSection: some View {
        Section {
            ForEach(Phase.allCases) { phase in
                DatePicker(selection: time(phase), displayedComponents: .hourAndMinute) {
                    PhaseLabel(phase: phase)
                }
            }
            Button("Reset Times") { model.schedule.fixedMinutes = ScheduleSettings.defaultFixedMinutes }
        } header: {
            Text("Switch Times")
        } footer: {
            orderWarning
        }
    }

    @ViewBuilder private var orderWarning: some View {
        if !model.plan.isInOrder(on: model.now) {
            WarningLabel(message: "These times are out of order, so some wallpapers may show at odd times.")
        }
    }

    private func offset(_ phase: Phase) -> Binding<Double> {
        Binding {
            Double(model.schedule.solarOffsets[phase] ?? 0)
        } set: {
            model.schedule.solarOffsets[phase] = Int(($0 / 5).rounded()) * 5
        }
    }

    private func offsetText(_ phase: Phase) -> String {
        let minutes = model.schedule.solarOffsets[phase] ?? 0
        let event = phase == .morning || phase == .day ? "sunrise" : "sunset"
        if minutes == 0 { return "At \(event)" }
        return "\(abs(minutes)) min \(minutes < 0 ? "before" : "after") \(event)"
    }

    private func time(_ phase: Phase) -> Binding<Date> {
        Binding {
            let minutes = model.schedule.fixedMinutes[phase] ?? 0
            return Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) ?? .now
        } set: {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
            model.schedule.fixedMinutes[phase] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }
    }

    private func search() {
        Task {
            matches = await model.places(matching: city)
            if matches.count == 1 { choose(matches[0]) }
        }
    }

    private func choose(_ place: Place) {
        model.schedule.place = place
        matches = []
        city = ""
    }
}

struct WallpapersTab: View {
    @Environment(AppModel.self) private var model
    @State private var confirmsRestore = false
    @State private var confirmsReplace = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("Set", selection: $model.family) {
                    ForEach(WallpaperFamily.allCases) { Text($0.rawValue).tag(Optional($0)) }
                    if model.family == nil {
                        Divider()
                        Text("Custom").tag(WallpaperFamily?.none)
                    }
                }
                ForEach(Phase.allCases) { row($0) }
            } footer: {
                Text("Pick a set, or mix wallpapers for each part of the day.")
            }
            Section {
                Button("Open Wallpaper Settings…", systemImage: "arrow.up.forward.app") { model.openWallpaperSettings() }
            } footer: {
                Text("To download a wallpaper, click it in System Settings and wait for it to finish.")
            }
            Section {
                LabeledContent("Saved", value: backupText)
                HStack {
                    Button("Restore Backup…") { confirmsRestore = true }
                        .disabled(!hasIntactBackup || model.isSwitching)
                    // Also the way out when the backup is damaged or missing.
                    Button("Replace Backup…") { confirmsReplace = true }
                        .disabled(model.status.backup == .none || model.isSwitching)
                }
            } header: {
                Text("Backup of Your Wallpaper Settings")
            }
            ErrorSection()
        }
        .formStyle(.grouped)
        .confirmationDialog("Restore your saved wallpaper settings?", isPresented: $confirmsRestore) {
            Button("Restore") { model.restoreBackup() }
        } message: {
            Text("Automatic switching will be turned off.")
        }
        .confirmationDialog("Replace the backup with your current wallpaper settings?", isPresented: $confirmsReplace) {
            Button("Replace", role: .destructive) { model.replaceBackup() }
        } message: {
            Text("The earlier backup can’t be recovered.")
        }
    }

    private var hasIntactBackup: Bool {
        if case .intact = model.status.backup { true } else { false }
    }

    private var backupText: String {
        switch model.status.backup {
        case .none: "Before the first switch"
        case .intact(let date): date.formatted(date: .abbreviated, time: .shortened)
        case .damaged: "Damaged"
        case .missing: "Missing"
        }
    }

    private func row(_ phase: Phase) -> some View {
        let wallpaper = model.wallpaper(for: phase)
        let isDownloaded = model.status.downloaded.contains(wallpaper)
        return HStack(spacing: 12) {
            WallpaperThumbnail(wallpaper: wallpaper, phase: phase).frame(width: 80, height: 50)
            VStack(alignment: .leading, spacing: 2) {
                Text(phase.name)
                Label {
                    Text(isDownloaded ? "Downloaded" : "Not Downloaded")
                } icon: {
                    Image(systemName: isDownloaded ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                        .foregroundStyle(isDownloaded ? .green : .orange)
                }
                .labelIconToTitleSpacing(4)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("\(phase.name) wallpaper", selection: choice(phase)) {
                ForEach(WallpaperFamily.allCases) { family in
                    Section(family.rawValue) {
                        ForEach(family.wallpapers) { Text($0.name).tag($0.id) }
                    }
                }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private func choice(_ phase: Phase) -> Binding<String> {
        Binding { model.wallpaper(for: phase).id } set: { model.selection[phase] = $0 }
    }
}

struct GeneralTab: View {
    @Environment(AppModel.self) private var model
    @State private var hasCopied = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Automatic switching", isOn: $model.isAutomatic)
                Toggle("Launch at login", isOn: Binding { model.loginItem != .off } set: { model.setLaunchesAtLogin($0) })
                if model.loginItem == .needsApproval {
                    LabeledContent {
                        Button("Open Settings…") { model.openLoginItemSettings() }
                    } label: {
                        WarningLabel(message: "Allow Walldrift in System Settings to finish turning this on.")
                    }
                }
                Toggle("Notify when the wallpaper changes",
                       isOn: Binding { model.notifies } set: { model.setNotifies($0) })
                if model.notificationsBlocked {
                    LabeledContent {
                        Button("Open Settings…") { model.openNotificationSettings() }
                    } label: {
                        WarningLabel(message: "Notifications are turned off for Walldrift in System Settings.")
                    }
                }
            }
            Section {
                Button("Test All 4 Switches") { Task { await model.runDryTest() } }
                ForEach(model.testResults) { result in
                    LabeledContent {
                        Label {
                            Text(result.problem ?? "Ready")
                        } icon: {
                            Image(systemName: result.problem == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(result.problem == nil ? .green : .orange)
                        }
                        .labelIconToTitleSpacing(4)
                    } label: {
                        PhaseLabel(phase: result.phase)
                        Text(result.wallpaper.name)
                    }
                }
            } header: {
                Text("Safe Test")
            } footer: {
                Text("Checks each switch without changing your wallpaper. To switch for real, use the menu bar buttons.")
            }
            Section {
                Button(hasCopied ? "Copied" : "Copy Debug Info", systemImage: hasCopied ? "checkmark" : "doc.on.doc") {
                    model.copyDebugInfo()
                    hasCopied = true
                }
                .task(id: hasCopied) {
                    try? await Task.sleep(for: .seconds(2))
                    hasCopied = false
                }
            } header: {
                Text("Help")
            } footer: {
                Text("A summary for bug reports. It leaves out your location and your name.")
            }
            ErrorSection()
        }
        .formStyle(.grouped)
    }
}

private struct ErrorSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let message = model.switchProblem {
            Section {
                WarningLabel(message: message)
                Button("Try Again", action: model.tryAgain)
            }
        }
        if let message = model.errorMessage {
            Section {
                WarningLabel(message: message)
            }
        }
    }
}

/// A phase name with its symbol, tinted lightly so color stays with the time of day.
struct PhaseLabel: View {
    let phase: Phase

    var body: some View {
        Label {
            Text(phase.name)
        } icon: {
            Image(systemName: phase.symbol)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(phase.tint)
        }
    }
}

/// Warning text in the normal text color, so it stays readable in light and dark.
struct WarningLabel: View {
    let message: String

    var body: some View {
        Label {
            Text(message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}
