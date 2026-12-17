import SwiftUI
import VigilSDK

/// Starts the SDK with the server and key the test launches it with, and logs the lines the test reads back inside an
/// operation.
@main struct E2EApp: App {
  init() {
    let environment = ProcessInfo.processInfo.environment
    guard let url = environment["VIGIL_URL"].flatMap(URL.init(string:)),
      let key = environment["VIGIL_KEY"]
    else {
      preconditionFailure("launch the e2e app with VIGIL_URL and VIGIL_KEY")
    }
    Vigil.start(url: url, key: key)
    let launched = Vigil.operation("e2e.launch", attributes: ["step": "init"])
    Vigil.log(.info, "e2e launched install=\(Vigil.installID)")
    Vigil.log(.error, "e2e cart.load_fail reason=offline")
    launched.end()
  }

  var body: some Scene {
    WindowGroup { Text("vigil e2e") }
  }
}
