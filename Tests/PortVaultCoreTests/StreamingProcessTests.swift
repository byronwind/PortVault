import Foundation
import Testing
@testable import PortVaultCore

// StreamingProcess drives every long-running child (tunnels). Its readabilityHandler must
// detach itself at EOF: Foundation re-fires the handler forever for an EOF'd descriptor,
// and a child that closes its own stdout (as `ssh -N` does) would otherwise burn a whole
// core from the moment the tunnel starts.

struct StreamingProcessTests {
    @Test func aChildThatClosesItsOwnStreamsStopsBeingMonitored() async throws {
        let process = StreamingProcess()
        var lines: [String] = []
        let linesLock = NSLock()
        process.onLine = { _, line in
            linesLock.lock()
            lines.append(line)
            linesLock.unlock()
        }

        // The child prints one line, then closes both pipe ends while it keeps running —
        // the parent's monitors are at EOF for a full second before the child exits.
        try process.start(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "echo hello; exec 1>&- 2>&-; sleep 1"]
        )

        // Give the EOF a moment to be processed, while the child is still alive.
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(process.isRunning)
        #expect(!process.isMonitoring(.stdout), "stdout is at EOF; its monitor must have detached")
        #expect(!process.isMonitoring(.stderr), "stderr is at EOF; its monitor must have detached")

        // Output that arrived before EOF is still delivered.
        linesLock.lock()
        let seen = lines
        linesLock.unlock()
        #expect(seen.contains("hello"))

        try await Task.sleep(nanoseconds: 1_000_000_000)
        #expect(!process.isRunning)
    }
}
