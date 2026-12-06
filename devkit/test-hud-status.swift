import Foundation
import SwiftUI

@main
struct HUDStatusTest {
    @MainActor
    static func main() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("hud.pid")
        func write(_ value: String) throws {
            try value.write(to: pidFile, atomically: true, encoding: .utf8)
        }
        let status = HUDRunStatus(read: { IKHUDRunStateAtPath(pidFile.path) }, setEnabled: { _ in
            fatalError("refresh must never start or stop the HUD")
        })
        precondition(status.state == nil)
        await status.refresh(for: .inactive)
        precondition(status.state == .stopped, "a visible UIKit window must finish its first read before activation")
        try write(String(getpid()))
        await status.refresh(for: .background)
        precondition(status.state == .stopped)
        await status.refresh(for: .active)
        precondition(status.state == .running, "foreground must refresh prior status")
        for invalid in ["", "-1", "0", "1", "2x", "2147483648", "000000000000000001"] {
            try write(invalid)
            await status.refresh()
            precondition(status.state == .unavailable)
        }
        try write("2147483647")
        await status.refresh()
        precondition(status.state == .stopped, "stale PID")
        try fm.removeItem(at: pidFile)
        precondition(mkfifo(pidFile.path, 0o600) == 0)
        await status.refresh()
        precondition(status.state == .unavailable, "reading a FIFO without a writer must finish")
        try fm.removeItem(at: pidFile)
        try fm.createSymbolicLink(at: pidFile, withDestinationURL: dir)
        await status.refresh()
        precondition(status.state == .unavailable)
        try fm.removeItem(at: pidFile)
        try write("\(getpid())\n")
        await status.refresh()
        precondition(status.state == .running, "retry must recover after a bad record")
        print("HUD status: visible/inactive cold launch, background, foreground and retry passed")
        print("HUD PID: live, absent, stale, malformed, oversized, FIFO and symlink passed")

        let firstRead = DispatchSemaphore(value: 1)
        let started = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let overlapping = HUDRunStatus(read: {
            if firstRead.wait(timeout: .now()) == .success {
                defer { firstRead.signal() }
                started.signal()
                precondition(resume.wait(timeout: .now() + 5) == .success)
                return .stopped
            }
            return .running
        }, setEnabled: { _ in fatalError("unexpected toggle") })
        let oldRead = Task { await overlapping.refresh(for: .inactive) }
        let entered = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: started.wait(timeout: .now() + 5) == .success)
            }
        }
        precondition(entered)
        await overlapping.refresh(for: .active)
        resume.signal()
        await oldRead.value
        precondition(overlapping.state == .running, "a late startup response must not undo a foreground refresh")

        let toggle = HUDRunStatus(read: { IKHUDRunStateAtPath(pidFile.path) }, setEnabled: { on in
            if on {
                try! String(getpid()).write(to: pidFile, atomically: true, encoding: .utf8)
            } else {
                try! FileManager.default.removeItem(at: pidFile)
            }
        })
        await toggle.setRunning(false)
        precondition(toggle.state == .stopped && !toggle.switching)
        await toggle.setRunning(true)
        precondition(toggle.state == .running && !toggle.switching)
        print("HUD status: overlapping reads and post-toggle confirmation passed")
    }
}
