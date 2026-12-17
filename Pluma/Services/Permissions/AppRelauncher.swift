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
        process.arguments = ["-c", "sleep 1; /usr/bin/open -n \"$0\"", Bundle.main.bundlePath]
        try? process.run()
        NSApp.terminate(nil)
    }
}
