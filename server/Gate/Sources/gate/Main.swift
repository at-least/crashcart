import Foundation
import GateRun

/// What the Makefile's targets run, from the repository's root.
@main struct Gate {
  static func main() {
    cleanUpWhenInterrupted()
    #if os(macOS)
      let parts = [serverPart, swiftSDKPart]
    #else
      let parts = [serverPart, kotlinSDKPart]
    #endif
    switch Array(CommandLine.arguments.dropFirst()) {
    case ["test"]:
      exit(runGate(parts, repository: ".", run: .whole, say: say))
    case ["quick"]:
      exit(runGate(parts, repository: ".", run: .quick(gate: "server/Gate"), say: say))
    case ["format"]:
      orExit {
        try swiftFormat(["format", "--in-place", "--parallel"])
        #if os(Linux)
          try formatKotlin()
        #endif
      }
    case ["release-smoke"]:
      orExit { try releaseSmoke(inDebian: false) }
    case ["release-smoke", "--in-debian"]:
      orExit { try releaseSmoke(inDebian: true) }
    default:
      say(.failed("gate: want test, quick, format or release-smoke [--in-debian]: make runs each"))
      exit(2)
    }
  }

  private static func orExit(_ work: () throws -> Void) {
    do {
      try work()
    } catch {
      exitIfInterrupted()
      say(.failed("gate: \(error)"))
      exit(1)
    }
  }
}

/// Unbuffered: the programs the gate runs write to the same terminal or log.
func say(_ line: Line) {
  switch line {
  case .passed(let text): FileHandle.standardOutput.write(Data("\(text)\n".utf8))
  case .failed(let text): FileHandle.standardError.write(Data("\(text)\n".utf8))
  }
}
