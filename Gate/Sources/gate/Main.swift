import Foundation
import OneGate

/// What `gate` runs from the repository's root beside OneGate's `test [--all]` and `format`: `release-smoke
/// [--in-debian]`.
@main struct Gate {
  static func main() {
    gateMain(
      test: TestCommand { _ in
        // two checkouts' runs share the machine's cores and its one Android emulator, crashcart-api34 on port 5580
        try holdTheGateLock(named: "crashcart")
        #if os(macOS)
          return [serverPart, swiftSDKPart]
        #else
          return [serverPart, kotlinSDKPart]
        #endif
      },
      commands: [
        Command("release-smoke", flags: ["--in-debian"]) { _, flags in
          try releaseSmoke(inDebian: flags["--in-debian"])
        }
      ])
  }
}
