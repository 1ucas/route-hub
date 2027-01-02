import Foundation
import MCP

/// How long the hub waits, and for what. Tests use shorter times.
struct HubTiming: Sendable {
    /// To open a connection to a remote MCP. Time in the browser does not count.
    var remoteConnect: Duration = .seconds(30)
    /// To start a local MCP. The first `npx` or `uvx` run downloads the package.
    var localConnect: Duration = .seconds(120)
    /// To fetch the list of tools, all pages included.
    var listTools: Duration = .seconds(30)
    /// To answer a ping after a call failed.
    var ping: Duration = .seconds(10)
    /// For the user to complete a sign-in.
    var signIn: Duration = .seconds(300)
    /// The first and the longest pause before connecting again.
    var firstRetry: Duration = .seconds(1)
    var longestRetry: Duration = .seconds(60)
    /// Then wait for a network change, wake or an explicit retry.
    var remoteRetries = 3
    var networkSettle: Duration = .seconds(3)
    /// A connection that lasted this long starts the pauses over.
    var stable: Duration = .seconds(30)
    /// How long the first `tools/list` of an agent waits for MCPs still starting. Agents give
    /// up after 30 seconds, and some ignore tools that appear later.
    var settle: Duration = .seconds(10)

    func retryDelay(afterFailures failures: Int) -> Duration {
        min(firstRetry * (1 << min(failures - 1, 16)), longestRetry)
    }
}

/// What the hub needs from outside. Everything here is replaced in the tests.
struct HubEnvironment: Sendable {
    var vault: CredentialVault
    var shellPath = ShellPath()
    var timing = HubTiming()
    var measurementLimits = ActivityMeasurements.Limits()
    var openBrowser: @Sendable (URL) async -> Bool
    /// Fixed, because servers compare it with the address registered for the client ID.
    var redirectURI = Hub.redirectURI
    /// For the requests to remote MCPs and their sign-in servers. No cookies and no cache on
    /// disk: responses hold the user's data.
    var sessionConfiguration: @Sendable () -> URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        // Calls run at the same time, and each holds a connection.
        configuration.httpMaximumConnectionsPerHost =
            HTTPClientTransport.defaultConfiguration.httpMaximumConnectionsPerHost
        return configuration
    }
}
