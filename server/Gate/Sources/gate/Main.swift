import Foundation
import OneGate

/// What the Makefile's targets run, from the repository's root: the gate's other commands are matched first, and
/// what is left asks for a run, `--all` for every step.
@main struct Gate {
  static func main() {
    #if os(macOS)
      let parts = [serverPart, swiftSDKPart]
    #else
      let parts = [serverPart, kotlinSDKPart]
    #endif
    switch Array(CommandLine.arguments.dropFirst()) {
    case ["format"]:
      exitOnError {
        try rewriteBySwiftFormat(swiftFiles())
        #if os(Linux)
          try formatKotlin()
        #endif
      }
    case ["release-smoke"]:
      exitOnError { try releaseSmoke(inDebian: false) }
    case ["release-smoke", "--in-debian"]:
      exitOnError { try releaseSmoke(inDebian: true) }
    case let words:
      exit(
        exitOnError {
          let run = try Run.asked(by: words, gate: "server/Gate")
          // two checkouts' runs share the machine's cores and its one Android emulator, crashcart-api34 on port 5580
          try holdTheGateLock(named: "crashcart")
          return runGate(parts, repository: ".", run: run)
        })
    }
  }
}
