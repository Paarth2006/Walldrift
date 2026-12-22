import Foundation
import WalldriftCore

/// Asks the current user's WallpaperAgent to quit so launchd starts a fresh copy.
/// Needs no administrator rights and touches no other process.
nonisolated struct WallpaperAgentRestarter: WallpaperRestarting {
    @concurrent func restart() async -> Bool {
        let old = agentPIDs()
        for pid in old { kill(pid, SIGTERM) }

        if await waitForNewAgent(replacing: old, seconds: 5) { return true }
        // launchd normally restarts it on its own. Start it explicitly if it didn't.
        _ = run("/bin/launchctl", ["kickstart", "gui/\(getuid())/com.apple.wallpaper.agent"])
        return await waitForNewAgent(replacing: old, seconds: 8)
    }

    private func waitForNewAgent(replacing old: Set<pid_t>, seconds: Int) async -> Bool {
        for _ in 0..<(seconds * 4) {
            try? await Task.sleep(for: .milliseconds(250))
            let fresh = agentPIDs().subtracting(old)
            guard !fresh.isEmpty else { continue }
            // Give it time to read its settings, then make sure it stayed up.
            try? await Task.sleep(for: .milliseconds(1500))
            return !agentPIDs().isDisjoint(with: fresh)
        }
        return false
    }

    private func agentPIDs() -> Set<pid_t> {
        let output = run("/usr/bin/pgrep", ["-x", "-U", "\(getuid())", "WallpaperAgent"])
        return Set(output.split(whereSeparator: \.isNewline).compactMap { pid_t($0) })
    }

    private func run(_ tool: String, _ arguments: [String]) -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
