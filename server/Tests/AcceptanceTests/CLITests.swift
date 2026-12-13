import CrashcartHarness
import Foundation
import Testing

@Test func cliMistakesAreAnsweredInTheirWords() async throws {
  try await withServer { server in
    _ = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    let cases: [(arguments: [String], words: String)] = [
      (["project", "create"], "Missing expected argument '<slug>'"),
      (["project", "create", "shop"], "a project is named shop already"),
      (["key", "create", "nosuch"], "no project is named nosuch"),
      (["token", "create", "daily-agent"], "a token is named daily-agent already"),
      (
        ["token", "create", "x", "--scope", "admin"],
        "The value 'admin' is invalid for '--scope <scope>'"
      ),
      (["token", "revoke", "nosuch"], "no token is named nosuch"),
      (["frobnicate"], "Unexpected argument 'frobnicate'"),
      (["logs", "shop"], "shop is not --<parameter>"),
    ]
    for (arguments, words) in cases {
      let run = try await server.run(arguments, environment: ["CRASHCART_TOKEN=\(token)"])
      #expect(run.end == .exited(2), "\(arguments)")
      #expect(run.stderr.contains(words), "\(arguments): \(run.stderr)")
    }
    let unknown = try await server.run(
      ["logs", "--project", "nosuch"], environment: ["CRASHCART_TOKEN=\(token)"])
    #expect(unknown.end == .exited(2))
    #expect(
      try errors(Data(unknown.stdout.utf8)).map(\.detail) == [
        "no project is named nosuch: the projects tool lists them"
      ])
  }
}

@Test func tokensAreShownOnce() async throws {
  try await withServer { server in
    let secret = try await createToken(server, "daily-agent")
    let list = try await server.run(["token", "list"])
    #expect(list.end == .exited(0))
    #expect(list.stdout.hasPrefix("daily-agent  agent  created "))
    #expect(!list.stdout.contains(secret))
    let journaled = try server.journal().filter { $0.contains(secret) }
    #expect(journaled.isEmpty)
    let projects = try await server.run(["projects"], environment: ["CRASHCART_TOKEN=\(secret)"])
    #expect(projects.end == .exited(0))
    #expect(try await server.run(["token", "revoke", "daily-agent"]).end == .exited(0))
    let revoked = try await server.run(["projects"], environment: ["CRASHCART_TOKEN=\(secret)"])
    #expect(revoked.end == .exited(2))
    #expect(try errors(Data(revoked.stdout.utf8)).map(\.code) == ["NOT_AUTHORIZED"])
  }
}
