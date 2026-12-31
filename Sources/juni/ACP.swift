import Foundation

@MainActor
final class ACP {
  private var supportsNotices = false
  private var sessions: [String: Agent] = [:]
  private var active: (id: String, task: Task<Void, Never>)?
  private var permission: (id: String, continuation: CheckedContinuation<Bool, Never>)?
  private let fixtureParent: URL?
  private let preapproved: Bool
  private let glimmerTools: Bool
  private let options: ProjectOptions

  init(parent: URL?, preapproved: Bool, glimmerTools: Bool = false, options: ProjectOptions = ProjectOptions()) {
    self.options = options
    self.glimmerTools = glimmerTools
    fixtureParent = parent
    self.preapproved = preapproved
  }

  private func cancel() {
    active?.task.cancel()
    permission?.continuation.resume(returning: false)
    permission = nil
  }

  func shutdown() async {
    cancel()
    await active?.task.value
    for agent in sessions.values { agent.toolkit?.shutdown() }
  }

  private func send(_ body: Object) {
    var message = body
    message["jsonrpc"] = "2.0"
    guard var bytes = try? JSONSerialization.data(withJSONObject: message) else { return }
    bytes.append(10)
    FileHandle.standardOutput.write(bytes)
  }

  private func authorize(_ call: Call, session: String) async -> Bool {
    guard !Task.isCancelled else { return false }
    if preapproved && !glimmerTools { return true }
    return await withCheckedContinuation { continuation in
      let key = UUID().uuidString
      permission = (key, continuation)
      let options = [
        ["optionId": "allow", "name": "Allow once", "kind": "allow_once"],
        ["optionId": "deny", "name": "Reject", "kind": "reject_once"],
      ]
      let request = sessions[session]?.toolkit?.permission(call)
      let tool: Object = [
        "toolCallId": call.id, "kind": call.kind, "title": request?.title ?? call.title,
        "rawInput": request?.input ?? call.args,
      ]
      send([
        "id": key, "method": "session/request_permission",
        "params": ["sessionId": session, "toolCall": tool, "options": options],
      ])
    }
  }

  func receive(_ line: String) {
    guard let request = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? Object else {
      send(["id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
      return
    }
    let params = request["params"] as? Object ?? [:]
    let session = params["sessionId"] as? String ?? ""
    let method = request["method"] as? String
    if method == nil {
      if let pending = permission, request["id"] as? String == pending.id {
        permission = nil
        let result = request["result"] as? Object
        let selection = result?["outcome"] as? Object
        pending.continuation.resume(
          returning: selection?["outcome"] as? String == "selected"
            && selection?["optionId"] as? String == "allow")
      }
      return
    }
    if method == "session/cancel" {
      if active?.id == session { cancel() }
      return
    }
    guard let id = request["id"] else { return }
    func result(_ value: Object) { send(["id": id, "result": value]) }
    func fail(_ message: String, _ code: Int = -32602) {
      send(["id": id, "error": ["code": code, "message": message]])
    }
    switch method {
    case "initialize":
      let capabilities = params["clientCapabilities"] as? Object
      let sessionCapabilities = capabilities?["session"] as? Object
      supportsNotices = sessionCapabilities?["notices"] is Object
      result([
        "protocolVersion": 1, "agentCapabilities": ["loadSession": fixtureParent != nil],
        "agentInfo": ["name": "juni", "version": Juni.version],
      ])
    case "session/new", "session/load":
      guard let cwd = params["cwd"] as? String, cwd.hasPrefix("/"),
        (try? URL(fileURLWithPath: cwd).resourceValues(forKeys: [.isDirectoryKey]).isDirectory)
          == true
      else { return fail("Expected an absolute workspace directory") }
      let resume = method == "session/load"
      let key = resume ? session : UUID().uuidString
      guard UUID(uuidString: key) != nil else { return fail("Invalid session identifier") }
      do {
        let agent: Agent
        let directory = URL(fileURLWithPath: cwd).resolvingSymlinksInPath()
        if let parent = fixtureParent, directory.deletingLastPathComponent().path == parent.path {
          let workspace = try Workspace(directory: directory, parent: parent)
          agent = try Agent(workspace: workspace, journal: Juni.sessionFile(key), resume: resume)
        } else {
          guard !resume else { return fail("Only scoped coding sessions can be loaded") }
          #if JUNI_DISCOVERY_STUDY
            let env = ProcessInfo.processInfo.environment
            guard glimmerTools, !options.auto,
              let input = CalculationInput.Policy(rawValue: env["JUNI_REPL_INPUT"] ?? "previous"),
              let policy = ToolDiscovery.Policy(rawValue: env["JUNI_POLICY"] ?? ""),
              let path = env["JUNI_STUDY_STORAGE"], path.hasPrefix("/")
            else { return fail("Expected isolated discovery study settings") }
            let strategy = ToolDiscovery(policy: policy, resetEachTurn: env["JUNI_RESET"] == "1")
            agent = try Agent(toolkit: Toolkit(directory, discovery: strategy, calculationPolicy: input,
              storage: URL(fileURLWithPath: path, isDirectory: true)))
          #else
            agent =
              glimmerTools ? try Agent(toolkit: options.toolkit(directory)) : try Agent()
          #endif
        }
        agent.update = { [weak self] change in
          if change["sessionUpdate"] as? String == "notice", self?.supportsNotices != true { return }
          self?.send(["method": "session/update", "params": ["sessionId": key, "update": change]])
        }
        agent.approve = { [weak self] call in await self?.authorize(call, session: key) ?? false }
        sessions[key] = agent
        if resume {
          for message in agent.history {
            guard let role = message["role"] as? String, ["user", "assistant"].contains(role),
              let text = message["content"] as? String, !text.isEmpty
            else { continue }
            agent.update([
              "sessionUpdate": role == "user" ? "user_message_chunk" : "agent_message_chunk",
              "content": ["type": "text", "text": text],
            ])
          }
        }
        result(resume ? [:] : ["sessionId": key])
      } catch { fail(error.localizedDescription) }
    case "session/prompt":
      guard active == nil else { return fail("Juni is busy", -32000) }
      guard let agent = sessions[session], let blocks = params["prompt"] as? [Object],
        !blocks.isEmpty,
        blocks.allSatisfy({ $0["type"] as? String == "text" && $0["text"] is String })
      else { return fail("Expected a known session and text prompt") }
      let prompt = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
      active = (
        session,
        Task { [self] in
          defer { active = nil }
          do {
            let reason = try await agent.turn(prompt)
            try Task.checkCancellation()
            result(["stopReason": reason])
          } catch {
            if Task.isCancelled {
              result(["stopReason": "cancelled"])
            } else {
              let prefix = agent.isLocalCommand(prompt) ? "" : "Juni / Mei at 127.0.0.1:18241 — "
              fail(prefix + error.localizedDescription, -32001)
            }
          }
        }
      )
    default: fail("Unknown method", -32601)
    }
  }
}
