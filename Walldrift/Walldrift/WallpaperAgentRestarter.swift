import Foundation
import os
import WalldriftCore

/// Asks the current user's WallpaperAgent to quit so launchd starts a fresh copy.
/// Needs no administrator rights and touches no other process.
nonisolated struct WallpaperAgentRestarter: WallpaperRestarting {
    @concurrent func restart() async -> Bool {
        let old = agentPIDs()
        for pid in old { kill(pid, SIGTERM) }

        if await waitForNewAgent(replacing: old, seconds: 5) { return true }
        // launchd normally restarts it on its own. Start it explicitly if it didn't.
        Log.app.notice("WallpaperAgent didn’t come back by itself")
        startAgent()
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

    /// Matches the full path of Apple's process, so nothing else with the same name is ever signalled.
    func agentPIDs() -> Set<pid_t> {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        return Set(pids.prefix(max(Int(count), 0)).filter { $0 > 0 && isAgent($0) })
    }

    private func isAgent(_ pid: pid_t) -> Bool {
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0 else { return false }
        let name = String(decoding: path.prefix(Int(length)), as: UTF8.self)
        guard name.hasPrefix("/System/"), name.hasSuffix("/WallpaperAgent") else { return false }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_uid == getuid()
    }

    private func startAgent() {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/launchctl")
        process.arguments = ["kickstart", "gui/\(getuid())/com.apple.wallpaper.agent"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            Log.app.error("launchctl didn’t run: \(error.localizedDescription, privacy: .public)")
        }
    }
}
