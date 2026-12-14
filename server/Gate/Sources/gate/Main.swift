import Foundation
import OneGate

/// What the Makefile's targets run, from the repository's root.
@main struct Gate {
  static func main() {
    #if os(macOS)
      let parts = [serverPart, swiftSDKPart]
    #else
      let parts = [serverPart, kotlinSDKPart]
    #endif
    let words = Array(CommandLine.arguments.dropFirst())
    switch words {
    case _ where words.first == "test":
      exit(
        exitOnError {
          let asked = try Run.asked(by: Array(words.dropFirst()), gate: "server/Gate")
          guard asked.rest.isEmpty else {
            throw Refused(
              "the gate's test takes no \(asked.rest.joined(separator: " ")): make test, or make test all=1 for every step"
            )
          }
          // two checkouts' runs share the machine's cores and its one Android emulator, crashcart-api34 on port 5580
          try holdTheGateLock(named: "crashcart")
          return runGate(parts, repository: ".", run: asked.run)
        })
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
    default:
      say(.failed("gate: want test [--all], format or release-smoke [--in-debian]: make runs each"))
      exit(2)
    }
  }
}
