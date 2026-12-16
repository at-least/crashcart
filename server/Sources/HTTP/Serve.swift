public import Domain
import Foundation
import Hummingbird
import Journal
import Logging
import NIOCore
public import Service

/// Serves the API on `host`:`port` (0 for any free port) until SIGTERM or SIGINT, saying the bound port in the
/// journal once it listens, and calling `listening` then; `reportsStored` is called after a batch stores a report, and
/// `clock` says the time; `chats` are those Telegram is set to tell, or nil while it is off. An address it cannot listen
/// on throws `ListenFailure`.
public func serve(
  _ service: Service, host: String, port: Int, version: String, chats: [Int64]?,
  clock: @escaping @Sendable () -> Timestamp, reportsStored: @escaping @Sendable () -> Void,
  listening: @escaping @Sendable () -> Void
) async throws {
  let api = Routes(
    service: service, chats: chats, version: version, reportsStored: reportsStored, clock: clock)
  let application = Application(
    responder: CallbackResponder { (request: Request, _: BasicRequestContext) in
      await api.respond(to: request)
    },
    configuration: ApplicationConfiguration(address: .hostname(host, port: port)),
    onServerRunning: { channel in
      journal(Listening(host: host, port: channel.localAddress?.port, version: version))
      listening()
    }, logger: Logger(label: "hummingbird"))
  do {
    try await application.runService()
  } catch let error as IOError where error.errnoCode == EADDRINUSE {
    throw ListenFailure.addressInUse
  } catch let error as IOError where error.errnoCode == EADDRNOTAVAIL {
    throw ListenFailure.noSuchAddress("\(error)")
  } catch let error as SocketAddressError.UnknownHost {
    throw ListenFailure.noSuchAddress("\(error)")
  } catch let error as SocketAddressError {
    throw ListenFailure.noSuchAddress("\(error)")
  } catch let error as IOError {
    throw ListenFailure.other("\(error)")
  }
}

/// Why serve could not listen on its address, in values the entry words: NIO's errors stay in this target.
public enum ListenFailure: Error {
  case addressInUse
  /// The host resolves to nothing, or to an address no interface of this machine has.
  case noSuchAddress(String)
  case other(String)
}

struct Listening: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "serve: listening"
  var host: String
  var port: Int?
  var version: String
}
