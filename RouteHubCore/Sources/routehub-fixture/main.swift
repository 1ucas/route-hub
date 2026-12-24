// A stdio MCP for the tests. Its behavior comes from the arguments:
//
//   (none)              tools: echo, environment, slow, pid, add_tool, quit, calls
//   --paged             lists one tool per page
//   --changes-early     adds a tool while the first tools/list is being answered
//   --hang              reads requests and never answers
//   --exit <status>     writes a line to stderr and quits
//   --initialize-first  quits unless the first message is `initialize`, as some SDKs do

import Foundation
import MCP

let arguments = CommandLine.arguments.dropFirst()

if arguments.contains("--hang") {
    while readLine() != nil {}
    exit(0)
}
if let index = arguments.firstIndex(of: "--exit") {
    FileHandle.standardError.write(Data("fixture: cannot start\n".utf8))
    exit(Int32(arguments[index + 1]) ?? 1)
}
if arguments.contains("--initialize-first") {
    serveInitializeFirst()
    exit(0)
}

let catalog = Catalog()
let server = Server(name: "fixture", version: "1.0.0", capabilities: [.tools(listChanged: true)])
let isPaged = arguments.contains("--paged")
let changesEarly = arguments.contains("--changes-early")

await server.setHandler(for: ListTools.self) { parameters, _ in
    let tools = await catalog.tools
    if changesEarly, !tools.contains(where: { $0.name == "early" }) {
        await catalog.add("early")
        try await server.notify(ToolListChangedNotification.message())
        try await Task.sleep(for: .milliseconds(200))
    }
    guard isPaged else { return ListTools.Result(tools: tools) }
    let index = parameters.cursor.flatMap(Int.init) ?? 0
    return ListTools.Result(
        tools: [tools[index]], nextCursor: index + 1 < tools.count ? String(index + 1) : nil)
}
await server.setHandler(for: CallTool.self) { parameters, _ in
    let argument = parameters.arguments?["value"]?.stringValue ?? ""
    let callCount = await catalog.countCall()
    switch parameters.name {
    case "echo":
        return .init(content: [.text(argument)])
    case "environment":
        return .init(content: [.text(ProcessInfo.processInfo.environment[argument] ?? "")])
    case "slow":
        try await Task.sleep(for: .seconds(Double(argument) ?? 1))
        return .init(content: [.text("done")])
    case "pid":
        return .init(content: [.text(String(getpid()))])
    case "add_tool":
        await catalog.add(argument)
        try await server.notify(ToolListChangedNotification.message())
        return .init(content: [.text("added")])
    case "quit":
        exit(3)
    case "calls":
        // How many calls got here, this one included. As an error, if asked to.
        return .init(content: [.text(String(callCount))], isError: argument == "fail")
    default:
        throw MCPError.invalidParams("Unknown tool \(parameters.name)")
    }
}
FileHandle.standardError.write(Data("fixture: ready\n".utf8))
try await server.start(transport: StdioTransport())
try await server.waitUntilFinished()

actor Catalog {
    private(set) var tools = ["echo", "environment", "slow", "pid", "add_tool", "quit", "calls"].map(tool)
    private var callCount = 0

    func add(_ name: String) { tools.append(Self.tool(name)) }

    func countCall() -> Int {
        callCount += 1
        return callCount
    }

    private static let hints: [String: Tool.Annotations] = [
        "echo": .init(readOnlyHint: true), "calls": .init(readOnlyHint: true),
        "quit": .init(destructiveHint: true),
    ]

    static func tool(_ name: String) -> Tool {
        Tool(
            name: name, description: "Fixture tool \(name)",
            inputSchema: ["type": "object", "properties": ["value": ["type": "string"]]],
            annotations: hints[name] ?? [])
    }
}

/// Written without the SDK, which accepts other first messages.
func serveInitializeFirst() {
    var isInitialized = false
    while let line = readLine() {
        guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
            let method = message["method"] as? String
        else { continue }
        if !isInitialized, method != "initialize" { exit(1) }
        isInitialized = true
        guard let id = message["id"] else { continue }
        let result: [String: Any] =
            method == "initialize"
            ? [
                "protocolVersion": "2025-06-18", "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "old", "version": "1"],
            ]
            : ["tools": [["name": "old_tool", "inputSchema": ["type": "object"]]]]
        let answer = try! JSONSerialization.data(
            withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result])
        print(String(decoding: answer, as: UTF8.self))
        fflush(stdout)
    }
}
