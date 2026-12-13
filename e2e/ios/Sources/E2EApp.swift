import CrashcartSDK
import SwiftUI

/// Starts the SDK with the server and key the test launches it with, and logs the lines the test reads back.
@main struct E2EApp: App {
  init() {
    let environment = ProcessInfo.processInfo.environment
    guard let url = environment["CRASHCART_URL"].flatMap(URL.init(string:)),
      let key = environment["CRASHCART_KEY"]
    else {
      preconditionFailure("launch the e2e app with CRASHCART_URL and CRASHCART_KEY")
    }
    Crashcart.start(url: url, key: key)
    Crashcart.log(.info, "e2e launched install=\(Crashcart.installID)")
    Crashcart.log(.error, "e2e cart.load_fail reason=offline")
  }

  var body: some Scene {
    WindowGroup { Text("crashcart e2e") }
  }
}
