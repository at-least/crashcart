import CrashcartHarness
import CrashcartWire
import Foundation
import Testing

/// An error the app logged at a Swift site of its own, as the SDK sends it the first time a launch logs one there.
func loggedError(_ message: String, line: Int) -> API.LoggedError {
  API.LoggedError(
    at: at(nowMilliseconds - 30_000), severity: .error, message: message,
    site: .swift(API.SwiftSite(fileID: "Shop/Checkout.swift", function: "pay(for:)", line: line)))
}

/// 1.0 is quiet; two launches of 2.0 log an error at one site, with other words and on another line after an edit:
/// one group, a logged error, whose new_error finding the deploy's first look opens, whose brief names the site, and
/// which ends no session.
@Test func anErrorTheAppLogsIsAGroupAndOpensNewError() async throws {
  try await withFolder { folder in
    try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      try await launches(server, key: key, version: "1.0", count: 4)
    }
    try await withServer(in: folder, clockOffsetSeconds: hourSeconds) { server in
      let key = try #require(try await keyOf(server))
      try await launches(
        server, key: key, version: "2.0", count: 4,
        logged: [
          loggedError("order 41 failed", line: 12), loggedError("order 97 failed", line: 14),
        ])
    }
    try await withServer(in: folder, clockOffsetSeconds: 2 * hourSeconds) { server in
      try await waitForJournal(server, #""msg":"serve: caught up""#)
      let token = try await createToken(server, "daily-agent")
      let second = try #require(try await deploys(server, token: token).first)
      #expect(second.version == "2.0")
      #expect(second.findings == [1])
      let groups = try await ask(server, token: token, ["groups", "--project", "shop"]).rows
      #expect(groups.map(\.outcome) == ["loggedError"])
      #expect(groups.map(\.events) == [2])
      #expect(
        groups.map(\.untrustedTitle) == ["Shop/Checkout.swift pay(for:): order 41 failed"])
      let text = try await brief(server, token: token, "1")
      #expect(text.contains("at pay(for:) (Shop/Checkout.swift:12)"), "\(text)")
      #expect(try await sessions(server, token: token) == (8, 0))
    }
  }
}
