import Foundation
import OneRPC
import Testing

@testable import GenerateAPI

@Test func theGeneratedFilesAreWhatTheSchemaGenerates() throws {
  let stale = try staleFiles(config(), root: root())
  #expect(
    stale == [],
    "not what sdk/api generates: swift run --package-path server/Gate GenerateAPI, and commit the result"
  )
}
