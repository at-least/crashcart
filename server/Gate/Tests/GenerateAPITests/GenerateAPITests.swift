import Foundation
import OneRPC
import Testing

@testable import GenerateAPI

@Test func theGeneratedFilesAreWhatTheSchemaGenerates() throws {
  let stale = try staleFiles(config(), root: root())
  #expect(
    stale == [],
    "not what sdk/api generates: run make generate, and commit the result"
  )
}
