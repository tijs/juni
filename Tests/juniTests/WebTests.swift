import Foundation
import Testing

@testable import juni

@Test func publicDestinationsOnly() throws {
  for value in [
    "file:///tmp/x", "http://localhost", "http://user@site.org", "https://example.org:9000/private",
    "http://127.1", "http://[::1]/", "http://printer.local", "https://site.org/path\n",
    "https://example.org\\@other.org", "https://site.org/#private", "http://10.0.0.1",
    "https://example.com@127.0.0.1/",
  ] {
    #expect(throws: Failure.self) { try PublicWeb(value) }
  }
  for ip in [
    "127.0.0.1", "169.254.169.254", "10.0.0.3", "172.16.0.1", "192.168.3.2", "100.64.5.4", "::1",
    "224.0.0.1", "198.18.5.3",
  ] {
    #expect(!PublicWeb.permitted(ip))
  }
  #expect(PublicWeb.permitted("1.1.1.1"))
  #expect(try PublicWeb("https://example.org/hello").port == 443)
  #expect(try PublicWeb.searchURL("a & b").address.hasSuffix("a%20%26%20b"))
}

@Test func feedIgnoresLocalAndMalformedLinks() throws {
  let xml =
    "<rss><channel><item><title>A</title><link>https://example.org/</link></item><item><title>bad</title><link>file:///tmp</link></item></channel></rss>"
  let results = try SearchFeed.parse(Data(xml.utf8))
  #expect(results.contains("example.org"))
  #expect(!results.contains("bad"))
  #expect(throws: Failure.self) { try SearchFeed.parse(Data(("<!DOCTYPE rss>" + xml).utf8)) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["JUNI_WEB_TESTS"] == "1"))
func liveWebReadAndSearch() async throws {
  let page = try await PublicWeb("https://example.org/").get(limit: 65536)
  #expect(try PublicWeb.text(page).contains("Example Domain"))
  let feed = try await PublicWeb.searchURL("Swift programming language").get(limit: 512 * 1024)
  #expect(try SearchFeed.parse(feed).contains("https://"))
}

@Test func pageTextSkipsScriptsAndMalformedMarkup() throws {
  let page =
    "<!doctype html><html><HEAD><SCRIPT type='text/javascript'>ignore me</SCRIPT></HEAD><style>body{}</style><p>A &amp; B</p><script>"
    + String(repeating: "<script>", count: 10000)
  #expect(try PublicWeb.text(Data(page.utf8)).trimmingCharacters(in: .whitespaces) == "A & B")
}

@Test func resolverDoesNotDelayCancellationOrStartARequest() async throws {
  await #expect(throws: Failure.self) {
    try await PublicWeb.lookup(seconds: 0.02) {
      Thread.sleep(forTimeInterval: 0.3)
      return "1.1.1.1"
    }
  }
  let pending = Task {
    try await PublicWeb.lookup {
      Thread.sleep(forTimeInterval: 0.3)
      return "1.1.1.1"
    }
  }
  pending.cancel()
  await #expect(throws: CancellationError.self) { try await pending.value }
}
