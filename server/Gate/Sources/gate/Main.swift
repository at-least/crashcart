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
    switch Array(CommandLine.arguments.dropFirst()) {
    case ["test"]:
      exit(runGate(parts, repository: ".", run: .changed(gate: "server/Gate")))
    case ["test", "all"]:
      exit(runGate(parts, repository: ".", run: .all))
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
      say(.failed("gate: want test [all], format or release-smoke [--in-debian]: make runs each"))
      exit(2)
    }
  }
}
