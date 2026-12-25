// vibenotch-hook — tiny adapter between agent hooks and the VibeNotch event socket.
//
// Always exits 0 and never prints to stdout, so it can never block or alter an agent.
// The protocol: README, "Other agents".

import Foundation
import VibeNotchKit

let usage = """
usage:
  vibenotch-hook claude                 read a Claude Code hook payload on stdin
  vibenotch-hook send                   forward protocol NDJSON from stdin as is
  vibenotch-hook emit --agent A --session S --event E [--cwd DIR] [--title T]
                     [--tool NAME] [--summary TEXT] [--message TEXT] [--parent SESSION]
                     [--pid N]

"""

func readStdin(limit: Int = 4 << 20) -> Data {
    var data = Data()
    let h = FileHandle.standardInput
    while data.count < limit {
        let chunk = h.availableData
        if chunk.isEmpty { break }
        data.append(chunk)
    }
    return data
}

func readJSONObject() -> [String: Any]? {
    let d = readStdin()
    return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
}

func emit(_ args: ArraySlice<String>) -> AgentEvent? {
    var opts: [String: String] = [:]
    var it = args.makeIterator()
    while let a = it.next() {
        guard a.hasPrefix("--") else { continue }
        opts[String(a.dropFirst(2))] = it.next() ?? ""
    }
    guard let agent = opts["agent"], let session = opts["session"], let raw = opts["event"],
          let kind = AgentEvent.Kind(rawValue: raw) else { return nil }
    var e = AgentEvent(agent: agent, session: session, kind: kind, ts: Date(),
                       cwd: opts["cwd"] ?? FileManager.default.currentDirectoryPath)
    e.title = opts["title"]
    e.message = opts["message"]
    if let t = opts["tool"] { e.tool = .init(name: t, summary: opts["summary"] ?? t) }
    e.parent = opts["parent"]
    if let p = opts["pid"].flatMap(Int32.init) { e.pid = p }
    return e
}

let argv = CommandLine.arguments
let mode = argv.count > 1 ? argv[1] : ""

switch mode {
case "claude":
    let env = ProcessInfo.processInfo.environment
    guard let j = readJSONObject(), let e0 = HookAdapters.claude(j), !HookAdapters.isScriptRun(environment: env) else { break }
    var e = e0
    if (j["hook_event_name"] as? String) == "PermissionRequest", e.kind == .permissionRequest,
       HookAdapters.canAnswer(entrypoint: env["CLAUDE_CODE_ENTRYPOINT"]) {
        // Ask VibeNotch; only an explicit click there produces a decision. Anything else: print
        // nothing, and the answer is given in Claude as usual.
        e.replyId = UUID().uuidString
        if let output = HookAdapters.permissionOutput(SocketClient.request(e), to: j) { print(output) }
    } else {
        SocketClient.send([e])
    }
case "send":
    let d = readStdin(limit: 1 << 20)
    if !d.isEmpty { SocketClient.send(d.last == 0x0A ? d : d + Data([0x0A])) }
case "emit":
    if let e = emit(argv.dropFirst(2)) { SocketClient.send([e]) }
    else { FileHandle.standardError.write(Data(usage.utf8)) }
case "-h", "--help", "help":
    FileHandle.standardError.write(Data(usage.utf8))
default:
    FileHandle.standardError.write(Data(usage.utf8))
}
exit(0)
