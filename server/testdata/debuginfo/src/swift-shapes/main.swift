// The Mach-O shapes the comparison with atos found: an @Observable class, whose macro's setter closures have line
// rows and no subprogram, and structs whose identical accessors the optimizer merges, so one body carries a local
// merged symbol and several global ones.
import Foundation
import Observation

@Observable final class Counter {
  var count = 0
  var label = ""
}

struct Album: Codable, Hashable {
  var id: String
  var title: String
}

struct Track: Codable, Hashable {
  var id: String
  var title: String
}

struct Artist: Codable, Hashable {
  var id: String
  var title: String
}

@inline(never) func touch<T>(_ value: inout T, _ change: (inout T) -> Void) { change(&value) }

@main struct Shapes {
  static func main() throws {
    let counter = Counter()
    counter.count += CommandLine.arguments.count
    counter.label = CommandLine.arguments.first ?? ""
    var album = Album(id: "a", title: "b")
    var track = Track(id: "c", title: "d")
    var artist = Artist(id: "e", title: "f")
    touch(&album.title) { $0 += "!" }
    touch(&track.title) { $0 += "?" }
    touch(&artist.title) { $0 += "." }
    let data = try JSONEncoder().encode([album.hashValue, track.hashValue, artist.hashValue])
    print(counter.count, counter.label, data.count)
  }
}
