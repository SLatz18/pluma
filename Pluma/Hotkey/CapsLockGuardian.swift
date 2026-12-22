import Foundation

/// Restores the keyboard if Pluma dies without cleaning up.
///
/// The HID remap lives in the driver and outlives the process, so a crash or a
/// Force Quit would otherwise leave Caps aliased to an inert F18 until the next
/// launch or a reboot. `applicationWillTerminate` does not run for SIGKILL or a
/// crash, and a signal handler cannot safely spawn a process.
///
/// So we hand the cleanup to a child that cannot crash with us: `sh` blocks
/// reading a pipe whose write end only Pluma holds. Any death closes the pipe,
/// the read returns EOF, and the child execs Pluma's own binary with
/// `--clear-caps-remap`. That reads each keyboard as it is *then* and removes
/// only our entry, so nothing another app changed in the meantime is undone.
@MainActor
final class CapsLockGuardian {
    static let shared = CapsLockGuardian(command: [
        Bundle.main.executablePath ?? CommandLine.arguments[0],
        CapsLockCommandLine.clearFlag
    ])

    /// The command travels as positional parameters, never inside the script.
    private static let script = #"cat > /dev/null; exec "$0" "$@""#

    private let command: [String]
    private var process: Process?
    private var pipe: Pipe?

    init(command: [String]) {
        self.command = command
    }

    var processIdentifier: Int32? { process?.processIdentifier }

    func arm() {
        guard !isArmed else { return }
        disarm()

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", Self.script] + command
        let stdin = Pipe()
        child.standardInput = stdin
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice

        do {
            try child.run()
            // Retaining the write end is what keeps the child blocked; letting
            // it deallocate would fire the cleanup immediately.
            process = child
            pipe = stdin
            DebugLog.log("caps guardian: armed (pid \(child.processIdentifier))")
        } catch {
            DebugLog.log("caps guardian: failed to arm: \(error.localizedDescription)")
        }
    }

    /// For use once Pluma has removed its entry itself.
    func disarm() {
        guard let child = process else { return }
        child.terminate()
        try? pipe?.fileHandleForWriting.close()
        process = nil
        pipe = nil
        DebugLog.log("caps guardian: disarmed")
    }

    var isArmed: Bool { process?.isRunning ?? false }
}

/// Launch arguments handled before SwiftUI starts: no window, menu bar item,
/// Dock icon or hotkey.
enum CapsLockCommandLine {
    static let clearFlag = "--clear-caps-remap"
    static let dryRunFlag = "--caps-dry-run"
    #if DEBUG
    static let guardianHostFlag = "--caps-guardian-host"
    static let storeFileFlag = "--caps-store-file"
    #endif

    /// - Returns: the exit status for a command, or nil to launch the app.
    @MainActor
    static func run(_ arguments: [String]) -> Int32? {
        var rest = Array(arguments.dropFirst())
        guard let command = rest.first else { return nil }
        #if DEBUG
        let commands = [clearFlag, dryRunFlag, guardianHostFlag]
        #else
        let commands = [clearFlag, dryRunFlag]
        #endif
        guard commands.contains(command) else { return nil }
        rest.removeFirst()

        #if DEBUG
        var remap = CapsLockHIDRemap.shared
        var storeFile: String?
        if rest.count == 2, rest[0] == storeFileFlag {
            storeFile = rest[1]
            remap = CapsLockHIDRemap(store: FileKeyboardStore(url: URL(fileURLWithPath: rest[1])))
            rest = []
        }
        #else
        let remap = CapsLockHIDRemap.shared
        #endif
        // An argument we do not understand must never fall through to a write
        // on the real keyboards.
        guard rest.isEmpty else { return 2 }

        switch command {
        case clearFlag:
            let report = try? remap.clear()
            return report?.remaining.isEmpty == true ? 0 : 1
        case dryRunFlag:
            guard let text = try? remap.dryRun() else { return 1 }
            print(text)
            return 0
        default:
            #if DEBUG
            // Test stand-in for the running app: arm, apply, wait to be killed.
            // Refuses to run against real keyboards.
            guard let storeFile else { return 2 }
            let guardian = CapsLockGuardian(command: [
                Bundle.main.executablePath ?? arguments[0], clearFlag, storeFileFlag, storeFile
            ])
            guardian.arm()
            guard guardian.isArmed, (try? remap.apply()) != nil else { return 1 }
            print("armed")
            fflush(stdout)
            Thread.sleep(forTimeInterval: 30)
            return 0
            #else
            return 2
            #endif
        }
    }
}
