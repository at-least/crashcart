public import Budget
import DebugInfo
public import Domain
import Retrace

/// Why a symbol file is refused: answered 400, in the release step's words.
public enum UploadRefusal: Error, Equatable, Sendable {
  /// Neither Mach-O nor ELF, and no R8 mapping whose header names its `# pg_map_id`: nothing in an app would name it.
  case noMapID
  case noUUID
  case noBuildID
  /// A stripped binary names no source file or line.
  case strippedMachO(uuid: String)
  case strippedELF(buildID: String)
  /// A Mach-O or ELF file that does not parse.
  case malformed(reason: String)
  /// Reading the file took more work than a file of its size needs.
  case tooMuchWork(TooMuchWork)
}

/// The ids a symbol file answers for, read from inside it: an R8 mapping's map id, each Mach-O slice's LC_UUID, an
/// ELF file's GNU build id.
public func identify(_ data: [UInt8], budget: inout WorkBudget) throws(UploadRefusal) -> [DebugID] {
  let slices: [SymbolFileSlice]?
  do {
    slices = try SymbolFile.slices(of: data, budget: &budget)
  } catch {
    switch error {
    case .malformed(let reason): throw .malformed(reason: reason)
    case .noSlice: throw .malformed(reason: error.description)
    case .tooMuchWork(let spent): throw .tooMuchWork(spent)
    }
  }
  guard let slices else {
    let mapID: MapID?
    do throws(TooMuchWork) {
      mapID = try MapID(mapping: data, budget: &budget)
    } catch {
      throw .tooMuchWork(error)
    }
    guard let id = mapID else {
      throw .noMapID
    }
    return [DebugID(kind: .r8Mapping, id: id.rawValue)]
  }
  guard !slices.isEmpty else {
    throw .malformed(reason: "the universal Mach-O header names no slice")
  }
  return try slices.map { slice throws(UploadRefusal) in
    switch (slice.format, slice.debugID) {
    case (.machO, nil): throw .noUUID
    case (.elf, nil): throw .noBuildID
    case (.machO, let uuid?):
      guard slice.hasDebugInfo else { throw .strippedMachO(uuid: uuid) }
      return DebugID(kind: .machO, id: uuid)
    case (.elf, let buildID?):
      guard slice.hasDebugInfo else { throw .strippedELF(buildID: buildID) }
      return DebugID(kind: .elf, id: buildID)
    }
  }
}
