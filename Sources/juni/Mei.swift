import Foundation

typealias Object = [String: Any]

struct Failure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

struct ContextLimit: LocalizedError {
  var errorDescription: String? {
    "This question and its tool results exceed Mei’s context window. Narrow the question or use a smaller source."
  }
}

struct Reply {
  var expectedModel = "majorana-1"

  var emptyStop: Bool {
    finish == "stop" && calls.isEmpty
      && content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  func validateAnswer() throws {
    guard finish == "stop" else {
      throw Failure("Unexpected finish reason: " + (finish ?? "missing"))
    }
    guard calls.isEmpty else {
      throw Failure("Mei returned tool fragments without a tool_calls finish. No actions taken.")
    }
    guard !emptyStop else {
      let tokens = (usage["completion_tokens"] as? Int).map { " (\($0) generated tokens)" } ?? ""
      throw Failure("Mei finished without visible text" + tokens + ". Try a shorter question.")
    }
  }
  var content = ""
  var calls: [Int: Object] = [:]
  var finish: String?
  var usage: Object = [:]

  mutating func consume(_ frame: Object) throws -> String {
    if let error = frame["error"] as? Object {
      throw Failure(error["message"] as? String ?? "Mei stream error")
    }
    guard frame["model"] as? String == expectedModel,
      let choices = frame["choices"] as? [Object]
    else { throw Failure("Unexpected Mei frame") }
    if let counts = frame["usage"] as? Object { usage = counts }
    guard let choice = choices.first else { return "" }
    if let reason = choice["finish_reason"] as? String { finish = reason }
    let delta = choice["delta"] as? Object ?? [:]
    for fragment in delta["tool_calls"] as? [Object] ?? [] {
      guard let index = fragment["index"] as? Int, index >= 0,
        let function = fragment["function"] as? Object
      else { throw Failure("Invalid tool fragment") }
      var call = calls[index] ?? ["type": "function"]
      if let id = fragment["id"] as? String { call["id"] = id }
      var parts = call["function"] as? Object ?? [:]
      for key in ["name", "arguments"] {
        parts[key] = (parts[key] as? String ?? "") + (function[key] as? String ?? "")
      }
      call["function"] = parts
      calls[index] = call
    }
    let text = delta["content"] as? String ?? ""
    content += text
    return text
  }
}

final class LocalOnly: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

@MainActor
struct Mei {
  static func stream(
    messages: [Object], model: String = "majorana-1", tools: [Object] = [],
    benchmark: Benchmark? = nil, seed: Int? = nil, emit: (String) -> Void
  ) async throws -> Reply {
    var body: Object = [
      "model": model, "messages": messages, "stream": true,
      "stream_options": ["include_usage": true], "temperature": 0,
      "reasoning_effort": "low", "max_tokens": 2048,
    ]
    if let seed { body["seed"] = seed }
    if !tools.isEmpty { body["tools"] = tools }
    #if JUNI_DISCOVERY_STUDY
      let base = URL(string: "http://127.0.0.1:18247")!
      body["seed"] = 17
    #else
      let base = benchmark?.endpoint ?? URL(string: "http://127.0.0.1:18241")!
    #endif
    var request = URLRequest(url: base.appendingPathComponent("v1/chat/completions"))
    if let benchmark {
      body["max_tokens"] = benchmark.reserve
      body["seed"] = 17
      request.setValue("Bearer " + benchmark.token, forHTTPHeaderField: "Authorization")
    }
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [:]
    config.timeoutIntervalForRequest = 120
    let session = URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    return try await withTaskCancellationHandler {
      let (bytes, response) = try await session.bytes(for: request)
      guard let http = response as? HTTPURLResponse else { throw Failure("Invalid Mei response") }
      guard http.statusCode == 200 else {
        var data = Data()
        for try await byte in bytes.prefix(4096) { data.append(byte) }
        if model == "glimmer-1.5-iq3", http.statusCode == 400,
          let object = try? JSONSerialization.jsonObject(with: data) as? Object,
          let error = object["error"] as? Object,
          error["code"] as? String == "context_length_exceeded"
        {
          throw ContextLimit()
        }
        throw Failure("Mei HTTP \(http.statusCode) " + String(decoding: data, as: UTF8.self))
      }
      var reply = Reply(expectedModel: model)
      for try await line in bytes.lines where line.hasPrefix("data:") {
        try Task.checkCancellation()
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
          guard reply.finish != nil else { throw Failure("Missing finish reason") }
          return reply
        }
        guard let frame = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? Object
        else { throw Failure("Malformed SSE") }
        let text = try reply.consume(frame)
        if !text.isEmpty { emit(text) }
      }
      throw Failure("Mei disconnected before completion")
    } onCancel: {
      session.invalidateAndCancel()
    }
  }
}
