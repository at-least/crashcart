import Budget
import Foundation
import Retrace
import Testing

/// `MapID(mapping:)` within the budget of the mapping's size, as the upload reads it.
func mapID(of data: [UInt8]) throws(TooMuchWork) -> MapID? {
  var budget = WorkBudget(reading: data.count)
  return try MapID(mapping: data, budget: &budget)
}

let r8Header = """
  # compiler: R8
  # compiler_version: 9.4.14
  # min_api: 26
  # pg_map_id: 5cb7076925f9237da96d422c5ca8b86b05a41c0103bed12bbbb794f42b022cf5
  # pg_map_hash: SHA-256 5cb7076925f9237da96d422c5ca8b86b05a41c0103bed12bbbb794f42b022cf5
  com.example.Main -> a:

  """

@Test func aMappingIsNamedByItsHeadersMapID() throws {
  #expect(
    try mapID(of: Array(r8Header.utf8))?.rawValue
      == "5cb7076925f9237da96d422c5ca8b86b05a41c0103bed12bbbb794f42b022cf5")
  #expect(try mapID(of: Array(r8Header.replacingOccurrences(of: "\n", with: "\r\n").utf8)) != nil)
}

@Test func aMappingWithoutAMapIDInItsHeaderHasNone() throws {
  let proguard = "com.example.Main -> a:\n    void main() -> a\n"
  #expect(try mapID(of: Array(proguard.utf8)) == nil)
  let afterTheFirstClass = "# compiler: R8\ncom.example.Main -> a:\n# pg_map_id: 5cb7\n"
  #expect(try mapID(of: Array(afterTheFirstClass.utf8)) == nil)
  #expect(try mapID(of: Array("# pg_map_id: 5CB7\n".utf8)) == nil)
  #expect(try mapID(of: Array("# pg_map_id:\n".utf8)) == nil)
  #expect(try mapID(of: Array(try read("cases/rp-basic-method-matches/mapping.txt"))) == nil)
}

@Test func aFrameCarriesItsMappingsIDAsItsFileName() {
  #expect(MapID(sourceFile: "r8-map-id-5cb7076925f9")?.rawValue == "5cb7076925f9")
  #expect(MapID(sourceFile: "Thread.java") == nil)
  #expect(MapID(sourceFile: "r8-map-id-") == nil)
}
