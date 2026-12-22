import Darwin
import Foundation
import Testing
@testable import TokenBarDock

/// The SIGTERM handler's record of who sent the signal. SIGTERM itself would end the test process, so these install
/// the same recording handler for SIGUSR2 and send that.
@Suite(.serialized)
struct TerminationSignalSenderTests {
    @Test
    func `the handler records the sending process`() {
        TerminationSignalSender.reset()
        defer {
            signal(SIGUSR2, SIG_DFL)
            TerminationSignalSender.reset()
        }
        #expect(TerminationSignalSender.recordedSender() == nil)
        #expect(TerminationSignalSender.install(for: SIGUSR2))
        // Other suites run child processes meanwhile, and one that exits just now hides the sender (see the next
        // test). That must be reported as hidden, never as another process, and sending again shows the sender.
        var sender: TerminationSignalSender.Sender?
        repeat {
            TerminationSignalSender.reset()
            #expect(kill(getpid(), SIGUSR2) == 0)
            sender = TerminationSignalSender.waitForSender(timeout: 30)
        } while sender == .hidden
        #expect(sender == .process(getpid()))
    }

    @Test
    func `a child's exit that replaced the sender is not taken for the sender`() {
        func recorded(_ pid: pid_t, _ code: Int32) -> TerminationSignalSender.Sender? {
            TerminationSignalSender.sender(fromMark: TerminationSignalSender.mark(pid: pid, code: code))
        }
        #expect(recorded(4321, 0) == .process(4321))
        #expect(recorded(0, 0) == .process(0))
        for code in [CLD_EXITED, CLD_KILLED, CLD_DUMPED] {
            #expect(recorded(4321, code) == .hidden)
        }
        #expect(TerminationSignalSender.sender(fromMark: 0) == nil)
        #expect(!TerminationSignalSender.describe(.hidden).contains("pid"))
    }

    @Test
    func `children exiting while signals arrive never put a wrong name in the record`() throws {
        TerminationSignalSender.reset()
        defer {
            signal(SIGUSR2, SIG_DFL)
            TerminationSignalSender.reset()
        }
        #expect(TerminationSignalSender.install(for: SIGUSR2))
        for _ in 0..<20 {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
            try child.run()
            while child.isRunning {
                TerminationSignalSender.reset()
                #expect(kill(getpid(), SIGUSR2) == 0)
                let sender = TerminationSignalSender.waitForSender(timeout: 30)
                #expect(sender == .process(getpid()) || sender == .hidden)
            }
        }
    }

    @Test
    func `the sender is named by its process name and path`() throws {
        let description = TerminationSignalSender.describe(getpid())
        #expect(description.hasPrefix("pid \(getpid()) ("))
        let executable = try #require(ProcessInfo.processInfo.arguments.first)
        #expect(description.contains((executable as NSString).lastPathComponent.prefix(15)))
    }

    @Test
    func `the kernel, an unknown sender and an exited one are told apart`() {
        #expect(TerminationSignalSender.describe(pid_t?.none) == "an unknown process")
        #expect(TerminationSignalSender.describe(0) == "the kernel")
        #expect(TerminationSignalSender.describe(99_999_999) == "pid 99999999 (exited)")
    }

    @Test
    func `waiting gives up when nothing was recorded`() {
        TerminationSignalSender.reset()
        #expect(TerminationSignalSender.waitForSender(timeout: 0.02) == nil)
    }
}
