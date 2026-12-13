import Foundation
import OneRPC

/// The SDKs' API: sdk/api/v1's schema, written as CrashcartWire's types (which the Swift SDK and the server compile), the
/// server's handlers (in the HTTP target, which imports CrashcartWire) and the Android SDK's Kotlin.
func config() -> Config {
  Config(
    pathPrefix: "v1/", schemaFolder: "sdk/api/v1/", swiftFolder: "sdk/swift/Sources/CrashcartWire/",
    kotlin: Kotlin(
      sourceRoot: "sdk/android/src/main/java/", package: "crashcart.sdk.api", visibility: .internal),
    server: Server(folder: "server/Sources/HTTP/Generated/", apiModule: "CrashcartWire"))
}

/// The repository's folder. A function: a global of main.swift is not initialized when the test imports it.
func root() -> URL {
  URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
}

do {
  try write(config(), root: root())
} catch {
  print(error)
  exit(1)
}
