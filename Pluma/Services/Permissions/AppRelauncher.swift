import AppKit

enum AppRelauncher {
    /// Quits and reopens pluma. macOS applies Screen Recording and Input
    /// Monitoring only to a freshly launched process.
    ///
    /// A detached shell reopens the bundle after this process has exited; the
    /// path is passed as an argument (`$0`), never spliced into the script.
    @MainActor
    static func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", """
            for attempt in $(/usr/bin/jot 150); do
              if ! kill -0 "$1" 2>/dev/null; then
                exec /usr/bin/open "$2"
              fi
              sleep 0.1
            done
            """, "pluma-relaunch", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        do {
            try process.run()
        } catch {
            DebugLog.log("Could not schedule restart: \(error.localizedDescription)", at: .quiet)
            return
        }
        NSApp.terminate(nil)
    }
}
