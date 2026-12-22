import Foundation

/// Runs one of macOS's own command-line tools and collects what it prints.
enum SystemToolOutput {
    /// What the tool printed, or nil when it could not start, failed, or was still running after `timeout` seconds, in
    /// which case it is stopped. This waits for the tool; never call it on the main thread.
    static func read(_ path: String, arguments: [String], timeout: TimeInterval?) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let deadline = timeout.map { timeout in
            let box = RunningProcess(process)
            let item = DispatchWorkItem { box.stop() }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: item)
            return item
        }
        // Ends when the tool exits or is stopped, either of which closes its end of the pipe.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline?.cancel()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        return data
    }
}

/// A run the deadline may stop from another queue.
private final class RunningProcess: @unchecked Sendable {
    private let process: Process

    init(_ process: Process) {
        self.process = process
    }

    func stop() {
        if self.process.isRunning {
            self.process.terminate()
        }
    }
}
