import Foundation
import SwiftUI

@main
struct HUDStatusTest {
    @MainActor
    static func main() async throws {
        func awaitSignal(_ semaphore: DispatchSemaphore) async -> Bool {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    continuation.resume(returning: semaphore.wait(timeout: .now() + 2) == .success)
                }
            }
        }
        let began = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let stopped = DispatchSemaphore(value: 0)
        let session = NotificationPreviewSession { active in
            precondition(!Thread.isMainThread, "preview filesystem and delivery must run off the UI thread")
            if active {
                began.signal()
                precondition(release.wait(timeout: .now() + 3) == .success, "main thread blocked by preview writer")
            } else {
                stopped.signal()
            }
            return true
        }
        let page = UUID(), nextPage = UUID()
        session.stop(page)
        precondition(stopped.wait(timeout: .now()) == .timedOut)
        session.start(page)
        let startedOffMain = await awaitSignal(began)
        precondition(startedOffMain)
        // The writer is still blocked. Main must process edit/exit/re-entry and coalesce renewals.
        for _ in 0..<30 { session.renew(page) }
        session.stop(page)
        session.start(nextPage)
        session.stop(page)
        session.stop(nextPage)
        release.signal()
        let didStop = await awaitSignal(stopped)
        precondition(didStop && began.wait(timeout: .now()) == .timedOut)
        let attempts = DispatchSemaphore(value: 1)
        let failure = NotificationPreviewSession { active in
            !active || attempts.wait(timeout: .now()) != .success
        }
        failure.start(page)
        let failureDeadline = Date().addingTimeInterval(2)
        while !failure.failed && Date() < failureDeadline { try await Task.sleep(nanoseconds: 5_000_000) }
        precondition(failure.failed)
        failure.renew(page)
        let retryDeadline = Date().addingTimeInterval(2)
        while failure.failed && Date() < retryDeadline { try await Task.sleep(nanoseconds: 5_000_000) }
        precondition(!failure.failed)
        failure.stop(page)
        attempts.signal()
        print("Notification preview: slow writer leaves main responsive, latest stop wins, failed renewal recovers")
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        // 故意让真实主队列无法处理探针。报告必须在主线程恢复之前出现在磁盘上。
        let stallURL = dir.appendingPathComponent("diagnostics/notification-editor-stall.log")
        let persisted = DispatchSemaphore(value: 0)
        let trace = NotificationEditorTrace { message in
            try! NotificationEditorTrace.saveReport(message, to: stallURL)
            persisted.signal()
        }
        trace.begin(page, stage: "navigation.open")
        trace.record("preview.start", id: page)
        trace.record("lease.write", id: page)
        trace.record("prefs.write")
        trace.record("ignored.old.page", id: nextPage)
        let duringStall: String = await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                precondition(persisted.wait(timeout: .now() + 4) == .success, "watchdog needs a responsive independent queue")
                let report = try! String(contentsOf: stallURL, encoding: .utf8)
                precondition(persisted.wait(timeout: .now() + 0.4) == .timedOut, "one report per stall")
                continuation.resume(returning: report)
            }
        }
        precondition(duringStall.contains("process=settings") && duringStall.contains("prefsWriteAttempts=1 leaseWriteAttempts=1") &&
            duringStall.contains("navigation.open > preview.start > lease.write > prefs.write") && !duringStall.contains("ignored.old.page"))
        let ms = duringStall.components(separatedBy: "mainWaitMs=")[1].prefix { $0.isNumber }
        precondition(Int(ms)! >= 2000)
        trace.setForeground(false)
        let quiet: Bool = await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume(returning: persisted.wait(timeout: .now() + 2.4) == .timedOut)
            }
        }
        precondition(quiet, "an inactive editor must not produce a stall report")
        trace.end(page)
        print("Editor watchdog: persisted during main stall at \(ms) ms; breadcrumbs, write counts, deduplication and inactive silence passed")
        let pidFile = dir.appendingPathComponent("hud.pid")
        let lease = dir.appendingPathComponent("lease.plist")
        var messages: [String] = []
        precondition(NotificationPreviewSession.writeLease(true, at: lease) { messages.append($0) })
        precondition((NSDictionary(contentsOf: lease)?["expires"] as? Double ?? 0) > Date().timeIntervalSince1970)
        precondition(NotificationPreviewSession.writeLease(false, at: lease) { messages.append($0) })
        precondition(!fm.fileExists(atPath: lease.path))
        try fm.createDirectory(at: lease, withIntermediateDirectories: false)
        let sentinel = lease.appendingPathComponent("keep")
        try Data([1]).write(to: sentinel)
        precondition(!NotificationPreviewSession.writeLease(false, at: lease) { messages.append($0) })
        precondition(fm.fileExists(atPath: sentinel.path))
        precondition(messages == ["com.islandkit.preview/notification", "com.islandkit.preview/end", "com.islandkit.preview/end"])

        for scenario in ["recover", "exhaust", "reopen"] {
            let starts = DispatchSemaphore(value: 0), stops = DispatchSemaphore(value: 0)
            let recover = DispatchSemaphore(value: 0)
            let cleanup = NotificationPreviewSession { active in
                if active { starts.signal(); return true }
                let ok = recover.wait(timeout: .now()) == .success
                stops.signal()
                return ok
            }
            cleanup.start(page)
            let didStart = await awaitSignal(starts)
            precondition(didStart)
            cleanup.stop(page)
            let first = await awaitSignal(stops)
            precondition(first)
            if scenario == "reopen" {
                cleanup.start(nextPage)
                let didReopen = await awaitSignal(starts)
                precondition(didReopen)
            } else {
                if scenario == "recover" { recover.signal() }
                let second = await awaitSignal(stops)
                precondition(second)
                if scenario == "exhaust" {
                    let third = await awaitSignal(stops)
                    precondition(third)
                }
            }
            try await Task.sleep(nanoseconds: 350_000_000)
            precondition(stops.wait(timeout: .now()) == .timedOut && cleanup.failed == (scenario == "exhaust"))
            if scenario == "exhaust" {
                let timeout = Date().addingTimeInterval(IKNotificationPreviewLeaseSeconds + 1)
                while cleanup.failed && Date() < timeout { try await Task.sleep(nanoseconds: 50_000_000) }
                cleanup.stop(nextPage)
                precondition(!cleanup.failed, "a reopened editor must not show a cleanup error for an expired lease")
            }
        }
        print("Preview cleanup: end delivered after deletion failure, retry recovers, bounded exhaustion and reopen passed")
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
