import Foundation

/// A benchmark process has no file tools of its own. The parent owns the
/// allowlist, visible checks, snapshots, model endpoint and wall deadline.
@MainActor
struct Benchmark {
  let endpoint: URL
  let token: String
  let reserve: Int
  let reviewAfterPass: Bool

  init(environment: [String: String]) throws {
    guard let address = environment["CODING_BRIDGE"],
      let url = URL(string: address), let port = url.port, (1024...65535).contains(port),
      address == "http://127.0.0.1:\(port)",
      let secret = environment["CODING_TOKEN"], !secret.isEmpty,
      let value = Int(environment["CODING_RESERVE"] ?? ""), (1...32767).contains(value)
    else { throw Failure("Expected a local coding benchmark bridge") }
    let review = environment["CODING_REVIEW"] ?? "off"
    guard ["off", "first-pass"].contains(review) else {
      throw Failure("Unknown benchmark review setting")
    }
    reviewAfterPass = review == "first-pass"
    endpoint = url
    token = secret
    reserve = value
  }

  func apply(_ call: Call) async throws -> String {
    var request = URLRequest(url: endpoint)
    request.httpMethod = "POST"
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: [
      "action": call.name, "args": call.args,
    ])
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [:]
    let client = URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
    defer { client.invalidateAndCancel() }
    let (data, response) = try await client.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200,
      let result = String(data: data, encoding: .utf8)
    else { throw Failure("Coding benchmark tool request failed") }
    return result
  }

  func emit(_ row: Object) throws {
    var data = try JSONSerialization.data(withJSONObject: row, options: .sortedKeys)
    data.append(10)
    FileHandle.standardOutput.write(data)
  }
}
