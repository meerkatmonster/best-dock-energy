import Darwin
import Foundation
import os
import TokenBarPauseKit

// MARK: - Who sent SIGTERM

/// Records which process sent SIGTERM, so an unexpected quit names its sender in the log.
///
/// ``TerminationSaves`` re-sends SIGTERM to the app itself after saving, so launchd's own log names Token Bar as the
/// sender and hides the real one (Orca's session watcher, a `pkill`, an installer). The handler installed here keeps
/// `si_pid` from the signal's info; the Dispatch handler that does the saving then logs that process at error level,
/// which the unified log keeps.
///
/// macOS keeps one `si_pid` per receiving process, not one per signal. When a child of the app exits between the
/// `kill` and the delivery, the kernel overwrites the sender with the child, and the handler is handed the child's
/// pid. Such info carries a child-status `si_code` (`CLD_EXITED` and the like) where a `kill` carries 0, so it is
/// recorded as ``Sender/hidden`` instead of naming a process that sent nothing.
enum TerminationSignalSender {
    enum Sender: Equatable {
        /// The process that sent the signal; 0 is the kernel.
        case process(pid_t)
        /// A child's exit replaced the sender before the signal was delivered, so nobody can tell who it was.
        case hidden
    }

    /// The sender's pid plus one, so zero means "nothing recorded" and the kernel (pid 0) stays distinguishable;
    /// ``hiddenMark`` when the sender was lost.
    /// Written only by the signal handler, as one aligned `sig_atomic_t`: the storage POSIX lets a handler write, and a
    /// single store, so no reader can see half of it.
    private nonisolated(unsafe) static let slot: UnsafeMutablePointer<sig_atomic_t> = {
        let slot = UnsafeMutablePointer<sig_atomic_t>.allocate(capacity: 1)
        slot.initialize(to: 0)
        return slot
    }()

    /// Computed, so the signal handler never runs a lazy initialiser.
    private static var hiddenMark: sig_atomic_t {
        -1
    }

    private static let logger = Logger(subsystem: TokenBarProduct.logSubsystem, category: "termination")

    /// Installs the recording handler for `signalNumber`: SIGTERM in the app, another signal in tests. Like the
    /// do-nothing handler it replaces, it keeps the default action from ending the process, and a caught signal is
    /// reset to the default by `exec` in the CLI processes the app spawns. `SA_RESTART` keeps `signal()`'s behaviour
    /// of restarting interrupted system calls. Returns false if `sigaction` failed.
    @discardableResult
    static func install(for signalNumber: Int32) -> Bool {
        // Lazy static initialisation is not async-signal-safe; make sure it has happened before any signal arrives.
        _ = self.slot
        var action = sigaction()
        action.__sigaction_u.__sa_sigaction = { _, info, _ in
            // Async-signal-safe: one store, no allocation, no locks.
            TerminationSignalSender.slot.pointee = TerminationSignalSender.mark(
                pid: info?.pointee.si_pid ?? 0,
                code: info?.pointee.si_code ?? 0)
        }
        action.sa_flags = SA_SIGINFO | SA_RESTART
        sigemptyset(&action.sa_mask)
        return sigaction(signalNumber, &action, nil) == 0
    }

    /// What to store for a signal whose info carries `pid` and `code`. Async-signal-safe: arithmetic only.
    static func mark(pid: pid_t, code: Int32) -> sig_atomic_t {
        code == 0 ? pid &+ 1 : self.hiddenMark
    }

    /// The sender a stored mark stands for, or nil for no signal.
    static func sender(fromMark mark: sig_atomic_t) -> Sender? {
        switch mark {
        case 0: nil
        case self.hiddenMark: .hidden
        default: .process(mark &- 1)
        }
    }

    /// The recorded sender, or nil if no signal has been recorded.
    static func recordedSender() -> Sender? {
        self.sender(fromMark: self.slot.pointee)
    }

    /// The recorded sender, waiting up to `timeout` for the signal handler: Dispatch learns of the signal from the
    /// kernel and can run its handler before the signal handler has run on the thread the signal was delivered to.
    static func waitForSender(timeout: TimeInterval = 0.2) -> Sender? {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let sender = self.recordedSender() { return sender }
            if Date() >= deadline { return nil }
            usleep(5000)
        }
    }

    /// Forgets the recorded sender. For tests.
    static func reset() {
        self.slot.pointee = 0
    }

    /// The words for a recorded sender, saying so when a child's exit hid it.
    static func describe(_ sender: Sender?) -> String {
        switch sender {
        case let .process(pid): self.describe(pid)
        case .hidden: "an unknown process (one of the app's own children exited at the same moment and hid it)"
        case nil: self.describe(pid_t?.none)
        }
    }

    /// "pid 123 (orca-provider-exec, /Applications/…)", "pid 123 (exited)", "the kernel", or "an unknown process".
    static func describe(_ pid: pid_t?) -> String {
        guard let pid else { return "an unknown process" }
        guard pid > 0 else { return "the kernel" }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let pathLength = proc_pidpath(pid, &path, UInt32(path.count))
        var name = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        let nameLength = proc_name(pid, &name, UInt32(name.count))
        let decode: ([CChar], Int32) -> String = { buffer, length in
            // Lossy on purpose: the log line names the sender as well as it can.
            // swiftlint:disable:next optional_data_string_conversion
            String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        switch (nameLength > 0, pathLength > 0) {
        case (true, true): return "pid \(pid) (\(decode(name, nameLength)), \(decode(path, pathLength)))"
        case (true, false): return "pid \(pid) (\(decode(name, nameLength)))"
        case (false, true): return "pid \(pid) (\(decode(path, pathLength)))"
        case (false, false): return "pid \(pid) (exited)"
        }
    }

    /// Logs the sender at error level. Called from the Dispatch handler, never from the signal handler.
    static func logSender() {
        let sender = self.describe(self.waitForSender())
        self.logger.error("SIGTERM from \(sender, privacy: .public); saving history and exiting")
    }
}
