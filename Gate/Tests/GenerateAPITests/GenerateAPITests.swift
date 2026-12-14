import Foundation
import OneRPC
import Testing

@testable import GenerateAPI

@Test func theGeneratedFilesAreWhatTheSchemaGenerates() throws {
  let stale = try staleFiles(config(), root: root())
  #expect(
    stale == [],
    "not what sdk/swift/Schema/v1 generates: run make generate, and commit the result"
  )
}
