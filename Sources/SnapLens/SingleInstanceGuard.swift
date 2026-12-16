import AppKit
import Darwin
import Foundation

/// Ensures only one SnapLens instance runs at a time.
/// Launching a second instance signals the running instance to trigger settings/capture and exits cleanly.
@MainActor
final class SingleInstanceGuard {
    static let reopenNotificationName = Notification.Name("com.dwh.SnapLens.reopen")

    private var lockFD: Int32 = -1
    private var reopenObserver: NSObjectProtocol?

    func acquirePrimaryInstanceLock() -> Bool {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("SnapLens", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lockPath = dir.appendingPathComponent("instance.lock").path

        let fd = open(lockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            return !isAnotherBundleInstanceRunning()
        }

        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            notifyRunningInstanceToReopen()
            return false
        }

        ftruncate(fd, 0)
        lseek(fd, 0, SEEK_SET)
        let pidStr = "\(ProcessInfo.processInfo.processIdentifier)\n"
        _ = pidStr.withCString { ptr in
            Darwin.write(fd, ptr, strlen(ptr))
        }

        self.lockFD = fd
        return true
    }

    func observeReopenRequests(_ handler: @escaping @MainActor () -> Void) {
        reopenObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.reopenNotificationName,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                handler()
            }
        }
    }

    func release() {
        if let observer = reopenObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            reopenObserver = nil
        }
        if lockFD >= 0 {
            flock(lockFD, LOCK_UN)
            close(lockFD)
            lockFD = -1
        }
    }

    private func isAnotherBundleInstanceRunning() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else {
            return false
        }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        return running.contains { $0.processIdentifier != currentPID }
    }

    private func notifyRunningInstanceToReopen() {
        DistributedNotificationCenter.default().postNotificationName(
            Self.reopenNotificationName,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}
