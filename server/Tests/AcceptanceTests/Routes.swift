import CrashcartHarness
import Foundation
import Testing

/// One error of the error shape, as a caller reads it.
struct ErrorItem: Decodable, Equatable {
  struct Source: Decodable, Equatable {
    var parameter: String
  }
  var status: String
  var code: String
  var title: String
  var detail: String
  var source: Source?
}

func errors(_ body: Data) throws -> [ErrorItem] {
  struct Shape: Decodable {
    var errors: [ErrorItem]
  }
  return try JSONDecoder().decode(Shape.self, from: body).errors
}

@Test func healthAnswersOkWithTheBacklog() async throws {
  try await withServer { server in
    let response = try await server.send(.get, "/health")
    #expect(response.status == 200)
    #expect(String(decoding: response.body, as: UTF8.self) == "ok, 0 reports waiting\n")
  }
}
