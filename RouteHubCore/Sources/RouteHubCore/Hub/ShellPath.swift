import Foundation
import MCP

/// The `PATH` of the user's shell.
///
/// An app opened from the Finder gets a minimal `PATH`, without the folders that hold `npx` or
/// `uvx`. So this asks the login shell, once, and only for `PATH`.
actor ShellPath {
    static let fallback = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    private let shell: URL
    private let timeout: Duration
    private var resolution: Task<String, Never>?

    init(shell: URL = ShellPath.userShell, timeout: Duration = .seconds(10)) {
        self.shell = shell
        self.timeout = timeout
    }

    func value() async -> String {
        if let resolution { return await resolution.value }
        let task = Task { [shell, timeout] in
            await Self.ask(shell, timeout: timeout) ?? Self.fallback
        }
        resolution = task
        return await task.value
    }

    /// Asks the shell again next time, for example after the user installed a missing tool.
    func invalidate() { resolution = nil }

    /// Finds `command` as a shell would: a path as it is, a name in `path`.
    static func locate(_ command: String, in path: String) -> URL? {
        let candidates: [String]
        if command.contains("/") {
            candidates = [NSString(string: command).expandingTildeInPath]
        } else {
            candidates = path.split(separator: ":").map { "\($0)/\(command)" }
        }
        return candidates.first { candidate in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory)
                && !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: candidate)
        }.map { URL(filePath: $0) }
    }

    static var userShell: URL {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell else {
            return URL(filePath: "/bin/zsh")
        }
        return URL(filePath: String(cString: shell))
    }

    /// Runs a login, interactive shell: `PATH` may be set in either kind of startup file. The
    /// markers separate the value from whatever those files print.
    private static func ask(_ shell: URL, timeout: Duration) async -> String? {
        let marker = "__ROUTEHUB_PATH__"
        guard
            let process = try? ChildProcess(
                executable: shell,
                // env, not $PATH: in fish that is a list.
                arguments: ["-l", "-i", "-c", "echo \(marker); /usr/bin/env; echo \(marker)"],
                environment: ProcessInfo.processInfo.environment, capturesOutput: true)
        else { return nil }
        // Until the second marker, not until the end: a startup file can leave something running
        // that keeps the pipe open.
        let sections = try? await Client.withTimeout(timeout) {
            var text = ""
            for await piece in process.output {
                text += piece
                let sections = text.components(separatedBy: marker)
                if sections.count >= 3 { return sections }
            }
            return []
        }
        process.kill()
        guard let sections, sections.count >= 3 else { return nil }
        return sections[1].split(separator: "\n")
            .first { $0.hasPrefix("PATH=") }
            .map { String($0.dropFirst("PATH=".count)) }
    }
}
