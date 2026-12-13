import Budget
import Domain
import Foundation
import Hummingbird
import Journal
import NIOCore
import Service
import Symbolicate

/// R8's mapping of a large app is near 100 MB.
let symbolFileLimitBytes = 500 << 20

extension Routes {
  func uploadSymbolFile(_ request: Request) async throws -> Response {
    guard let slug = request.uri.queryParameters["project"].map(String.init), !slug.isEmpty else {
      throw APIError.parameter(
        .required, "project",
        "project is required: the slug of the project the symbol file's app is (crashcart project create)"
      )
    }
    guard let project = try await service.project(slug: slug) else {
      throw APIError(
        status: .notFound, code: .notFound,
        detail: "no project is named \(slug): crashcart project create \(slug) creates it",
        parameter: "project")
    }
    let tooLarge = APIError(
      status: .badRequest, code: .invalid,
      detail:
        "the symbol file is past the \(symbolFileLimitBytes)-byte limit: upload one binary's file, not an "
        + "archive of several")
    // a length declared past the limit is refused before a byte of it is read
    let declared = request.headers[.contentLength].flatMap { Int($0) } ?? 0
    guard declared <= symbolFileLimitBytes else { throw tooLarge }
    // each part appended as it arrives into one array sized by the request's length, so the file is held once,
    // never as the collected body and its copy beside it
    var bytes: [UInt8] = []
    bytes.reserveCapacity(declared)
    for try await part in request.body {
      guard bytes.count + part.readableBytes <= symbolFileLimitBytes else { throw tooLarge }
      bytes.append(contentsOf: part.readableBytesView)
    }
    let ids: [DebugID]
    var budget = WorkBudget(reading: bytes.count)
    do {
      ids = try identify(bytes, budget: &budget)
    } catch {
      throw words(error)
    }
    try await service.storeSymbolFile(bytes, ids: ids, project: project.id, now: clock())
    journal(SymbolFileStored(project: slug, symbolFiles: ids.map(StoredID.init)))
    return jsonResponse(.ok, encoded(SymbolFileAnswer(symbolFiles: ids.map(StoredID.init))))
  }

  func words(_ refusal: UploadRefusal) -> APIError {
    let detail =
      switch refusal {
      case .noMapID:
        "the body is neither Mach-O nor ELF, and as an R8 mapping its header names no # pg_map_id, so "
          + "nothing in an app would name it: upload the mapping.txt R8 writes (ProGuard's has no id), a "
          + "dSYM's DWARF file or an unstripped ELF library"
      case .noUUID:
        "the Mach-O file has no LC_UUID: upload the DWARF file inside the build's dSYM"
      case .noBuildID:
        "the ELF file has no GNU build id: link it with --build-id, as the NDK does by default"
      case .strippedMachO(let uuid):
        "the Mach-O file \(uuid) holds no debug info: upload the DWARF file inside the build's dSYM, not "
          + "the binary"
      case .strippedELF(let buildID):
        "the ELF file \(buildID) is stripped, so it names no source line: upload the unstripped library "
          + "the NDK build leaves beside it"
      case .malformed(let reason):
        "the symbol file does not read: \(reason)"
      case .tooMuchWork(let spent):
        "the symbol file costs more to read than a symbol file of its size (\(spent)): it is corrupt or crafted; "
          + "upload the file the build wrote"
      }
    return APIError(status: .badRequest, code: .invalid, detail: detail)
  }
}

struct StoredID: Encodable {
  var kind: String
  var debugID: String

  init(_ id: DebugID) {
    kind = id.kind.rawValue
    debugID = id.id
  }

  enum CodingKeys: String, CodingKey {
    case kind
    case debugID = "debug_id"
  }
}

struct SymbolFileAnswer: Encodable {
  var symbolFiles: [StoredID]

  enum CodingKeys: String, CodingKey {
    case symbolFiles = "symbol_files"
  }
}

struct SymbolFileStored: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "symbols: stored"
  var project: String
  var symbolFiles: [StoredID]

  enum CodingKeys: String, CodingKey {
    case msg, project
    case symbolFiles = "symbol_files"
  }
}
