import Foundation

struct PublicWeb {
  let host: String
  let address: String
  let port: Int

  init(_ value: String) throws {
    guard value.utf8.count <= 2048,
      value.utf8.allSatisfy({ (33...126).contains($0) && $0 != 92 }),
      let url = URLComponents(string: value), let host = url.host?.lowercased(),
      let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
      url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
      host.contains("."), host.utf8.count <= 253, !host.hasSuffix(".local"),
      host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
        (1...63).contains(label.count) && label.first != "-" && label.last != "-"
          && label.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
          )
      }), host.split(separator: ".").last?.allSatisfy(\.isLetter) == true,
      value.hasPrefix(scheme + "://" + host),
      ["/", "?", ""].contains(String(value.dropFirst(scheme.count + 3 + host.count).prefix(1)))
    else {
      throw Failure(
        "Use a public HTTP or HTTPS URL with a lowercase domain, no credentials, port or fragment.")
    }
    self.host = host
    address = value
    port = scheme == "https" ? 443 : 80
  }

  static func permitted(_ ip: String) -> Bool {
    let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
    let bytes = parts.compactMap { UInt8($0) }
    guard parts.count == 4, bytes.count == 4 else { return false }
    let a = bytes[0]
    let b = bytes[1]
    let c = bytes[2]
    return
      !(a == 0 || a == 10 || a == 127 || a >= 224 || (a == 100 && (64...127).contains(b))
      || (a == 169 && b == 254) || (a == 172 && (16...31).contains(b))
      || (a == 192 && (b == 0 || b == 168 || (b == 88 && c == 99)))
      || (a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100)))
      || (a == 203 && b == 0 && c == 113))
  }

  private func resolve() throws -> String {
    var hints = addrinfo()
    hints.ai_family = AF_INET
    hints.ai_socktype = SOCK_STREAM
    var first: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, &hints, &first) == 0, let first else {
      throw Failure("No IPv4 address for " + host)
    }
    defer { freeaddrinfo(first) }
    var cursor: UnsafeMutablePointer<addrinfo>? = first
    var chosen: String?
    while let item = cursor?.pointee {
      var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      guard
        getnameinfo(
          item.ai_addr, item.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST)
          == 0,
        let ip = String(
          bytes: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, encoding: .utf8),
        Self.permitted(ip)
      else { throw Failure("Only public destinations are allowed.") }
      if chosen == nil { chosen = ip }
      cursor = item.ai_next
    }
    guard let chosen else { throw Failure("No public IPv4 address.") }
    return chosen
  }

  // The system resolver is blocking. Return control on cancellation or timeout
  // even when a pending lookup cannot itself be interrupted. Only the caller
  // of this method can start the HTTP request.
  static func lookup(seconds: Double = 7, resolve: @escaping @Sendable () throws -> String)
    async throws -> String
  {
    let events = AsyncThrowingStream<String, Error> { continuation in
      let timer = Task {
        try await Task.sleep(for: .seconds(seconds))
        continuation.finish(throwing: Failure("DNS lookup timed out."))
      }
      DispatchQueue.global(qos: .utility).async {
        do {
          continuation.yield(try resolve())
          continuation.finish()
        } catch { continuation.finish(throwing: error) }
      }
      continuation.onTermination = { _ in timer.cancel() }
    }
    for try await ip in events { return ip }
    throw CancellationError()
  }

  func get(limit: Int) async throws -> Data {
    let ip = try await Self.lookup { try resolve() }
    try Task.checkCancellation()
    // Pin the validated address. No redirects, cookies, proxies or user curl configuration.
    let bytes = try await ToolProcess.run(
      "/usr/bin/curl",
      [
        "-q", "--silent", "--globoff", "--noproxy", "*", "--ipv4", "--proto", "=http,https",
        "--resolve", "\(host):\(port):\(ip)", "--connect-timeout", "7", "--max-time", "25",
        "--max-filesize", String(limit), "--user-agent",
        "Juni/\(Juni.version) (local macOS client)",
        "--write-out", "%{http_code}", "--url", address,
      ], limit: limit + 3, seconds: 30)
    let code = String(decoding: bytes.suffix(3), as: UTF8.self)
    guard bytes.count >= 3, code == "200" else {
      throw Failure("HTTP \(code). Redirects are not followed. No file saved.")
    }
    return Data(bytes.dropLast(3))
  }

  static func searchURL(_ query: String) throws -> PublicWeb {
    guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, query.utf8.count <= 400,
      let q = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
    else { throw Failure("Expected a short search query.") }
    return try PublicWeb("https://www.bing.com/search?format=rss&q=" + q)
  }

  static func text(_ data: Data) throws -> String {
    guard var text = String(data: data, encoding: .utf8), !text.contains("\0") else {
      throw Failure("Expected UTF-8. Use download for binary files.")
    }
    if text.lowercased().contains("<html") || text.lowercased().contains("<!doctype html") {
      let scanner = Scanner(string: text)
      scanner.charactersToBeSkipped = nil
      scanner.caseSensitive = false
      var visible = ""
      while !scanner.isAtEnd {
        try Task.checkCancellation()
        visible += scanner.scanUpToString("<") ?? ""
        guard scanner.scanString("<") != nil else { break }
        let name = scanner.scanCharacters(from: .letters)?.lowercased()
        _ = scanner.scanUpToString(">")
        guard scanner.scanString(">") != nil else { break }
        if let name, name == "script" || name == "style" {
          _ = scanner.scanUpToString("</" + name + ">")
          _ = scanner.scanString("</" + name + ">")
        }
        visible += " "
      }
      text = visible.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
      text = text.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(
        of: "&nbsp;", with: " ")
    }
    return text
  }
}

final class SearchFeed: NSObject, XMLParserDelegate {
  private var fields = [String: String]()
  private var collecting = false
  private var field = ""
  private var results = [String]()

  static func parse(_ data: Data) throws -> String {
    guard let xml = String(data: data, encoding: .utf8), !xml.uppercased().contains("<!DOCTYPE")
    else { throw Failure("Unexpected search feed.") }
    let parser = XMLParser(data: data)
    parser.shouldResolveExternalEntities = false
    let feed = SearchFeed()
    parser.delegate = feed
    guard parser.parse(), !feed.results.isEmpty else {
      throw Failure("Search returned no usable results.")
    }
    return feed.results.joined(separator: "\n\n")
  }

  func parser(
    _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
    qualifiedName: String?, attributes: [String: String]
  ) {
    if elementName == "item" {
      collecting = true
      fields = [:]
    }
    field = elementName
  }
  func parser(_ parser: XMLParser, foundCharacters string: String) {
    if collecting && ["title", "link", "description"].contains(field) {
      fields[field, default: ""] += string
    }
  }
  func parser(
    _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
    qualifiedName: String?
  ) {
    field = ""
    guard elementName == "item" else { return }
    collecting = false
    guard results.count < 5, let title = fields["title"], let link = fields["link"],
      (try? PublicWeb(link)) != nil
    else { return }
    let snippet = fields["description"] ?? ""
    results.append("\(title.prefix(160))\n\(link)\n\(snippet.prefix(240))")
  }
}
