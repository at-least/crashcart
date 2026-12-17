import Foundation
import OneGate

/// What `gate` runs from the repository's root beside OneGate's `test [--all]` and `format`.
@main struct Gate {
  static func main() {
    gateMain(
      on: [.linux, .macOS],
      test: TestCommand { _ in
        // two checkouts' runs share the machine's cores and its one Android emulator, vigil-api34 on port 5580
        try holdTheGateLock(named: "vigil")
        return [
          testdataScriptsPart, serverPart,
          kotlinSDKPart(environment: ProcessInfo.processInfo.environment), swiftSDKPart,
        ]
      },
      commands: [
        // the API's code from sdk/swift/Schema/v1
        Command("generate") { _, _ in
          try run([
            "swift", "run", "--package-path", "Gate", "--build-system", "native", "GenerateAPI",
          ])
        },
        // the binary the box runs, bin/vigil-linux-amd64, built and then started once on a database its init
        // made; not part of `gate test`, which builds the debug configuration alone: a release build after a change
        // takes 20 s to 4 minutes
        Command("linux") { _, _ in
          try run(["scripts/release-build.sh"])
          try releaseSmoke(inDebian: false)
        },
        // what RUNBOOK.md asks before the binary is copied to the box: `linux`, then the same run alone in a bare
        // Debian 13 container holding only debian/packages.txt's run section (Docker, and Debian's mirror for them)
        Command("release-check") { _, _ in
          try run(["scripts/release-build.sh"])
          try releaseSmoke(inDebian: false)
          try releaseSmoke(inDebian: true)
        },
      ])
  }
}
