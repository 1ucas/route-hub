// The stdio MCP that agents start. See `Connector` for what it does.

import Darwin
import Foundation
import RouteHubIPC

// A closed pipe is an error to handle, not a reason to die silently.
signal(SIGPIPE, SIG_IGN)

let paths = HubPaths.current()
let connector = Connector(socket: paths.socket) {
    try Connector.openContainingApp(of: Bundle.main.executableURL!, paths: paths)
}
do {
    try connector.run()
} catch {
    FileHandle.standardError.write(Data("routehub-connector: \(error.localizedDescription)\n".utf8))
    exit(1)
}
