import Foundation
import GateRun

/// What the Makefile's targets run, from the repository's root.
@main struct Gate {
  static func main() {
    cleanUpWhenInterrupted()
    switch Array(CommandLine.arguments.dropFirst()) {
    case ["test"]:
      #if os(macOS)
        let sdk = swiftSDKPart
      #else
        let sdk = kotlinSDKPart
      #endif
      exit(runGate([serverPart, sdk], say: say))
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
      say(.failed("gate: want test, format or release-smoke [--in-debian]: make runs each"))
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
