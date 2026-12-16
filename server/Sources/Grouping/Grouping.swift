import Crypto
public import Domain

/// The errors with one fingerprint in a project are one group.
public struct GroupKey: Equatable, Sendable {
  /// SHA-256 of the frames that decide it, in lower-case hex.
  public var fingerprint: String
  /// The exception and the first line of its message, as the client or the platform wrote them; for a logged error,
  /// its site and its message's first line.
  public var title: String
  /// A crash, a hang or a logged error.
  public var outcome: Outcome
}

/// The frames of each exception a group is told by: past them, a frame is the same bug called from elsewhere.
public let framesPerFingerprint = 5
let maxTitleCharacters = 200

/// What grouping makes of a read report.
public enum Grouped: Equatable, Sendable {
  /// A kill, or a death that failed nobody.
  case noError
  case group(GroupKey)
  /// An error whose deciding frames a symbol file of the app's own would name, read without it: the files it lacked,
  /// sorted. Its fingerprint would change once a file arrives, so it joins no group.
  case unsymbolicated(missing: [DebugID])
}

/// An error's group, by each exception's type and its innermost `framesPerFingerprint` deciding frames: its frames in
/// the app's own binaries, or all of them when it has none there. Lines are left out of a frame, so an edit elsewhere
/// in its function keeps its group. A frame in a binary of `symbolless` (the project's declared symbol-less
/// binaries, by file name) lacks no file: it is its binary and offset, or the unwinder's name, as a platform's is. A
/// logged error is grouped by its site alone, its severity and its frames past the Kotlin SDK's own, which a retrace
/// names when R8 inlined the SDK's `log` into its caller: its message carries ids, addresses and the device's
/// language, which would make one bug many groups.
public func grouped(_ resolved: Resolved, appBinaries: [String], symbolless: [String]) -> Grouped {
  guard resolved.outcome.isError, let first = resolved.exceptions.first else {
    return .noError
  }
  var parts: [String] = []
  // lookup: sorted where it is answered
  var missing: Set<DebugID> = []
  for thrown in resolved.exceptions {
    let frames = resolved.outcome == .loggedError ? sitesFrames(thrown.frames) : thrown.frames
    let own = frames.filter { isAppOwn($0, appBinaries: appBinaries) }
    let deciding = (own.isEmpty ? frames : own).prefix(framesPerFingerprint)
    missing.formUnion(
      deciding.compactMap { lackedFile(of: $0, appBinaries: appBinaries, symbolless: symbolless) })
    // a mapping any of its frames names also names the exception's class
    missing.formUnion(thrown.frames.compactMap(lackedMapping))
    parts.append(([thrown.type] + deciding.map(signature)).joined(separator: "\n"))
  }
  guard missing.isEmpty else {
    return .unsymbolicated(missing: missing.sorted())
  }
  let text = ([resolved.outcome.rawValue] + parts).joined(separator: "\n\n")
  let digest = SHA256.hash(data: Array(text.utf8))
  let message = first.message?.split(separator: "\n", maxSplits: 1).first.map(String.init)
  let named =
    resolved.outcome == .loggedError
    ? sitesFrames(first.frames).first.map(signature) ?? first.type : first.type
  let title = message.map { "\(named): \($0)" } ?? named
  return .group(
    GroupKey(
      fingerprint: lowercaseHex(digest),
      title: String(title.prefix(maxTitleCharacters)), outcome: resolved.outcome))
}

/// A logged error's frames from the app's call of the SDK's `log`: the SDK's own frames before it go, all of them
/// when nothing follows (a site made of the SDK alone is still the SDK's).
private func sitesFrames(_ frames: [Frame]) -> [Frame] {
  let past = frames.drop {
    if case .java(let java) = $0 { java.className.hasPrefix(kotlinSDKPackage) } else { false }
  }
  return past.isEmpty ? frames : Array(past)
}

/// The package of the Kotlin SDK's classes, as a mapping retraces them.
let kotlinSDKPackage = "crashcart.sdk."

/// The symbol file of the app's own a native frame was read without: one missing, or one that could not be read,
/// which depends on the other files its report named. A platform's binary never lacks one: no upload answers it, and
/// its frame is told by its binary and offset, or the unwinder's name.
private func lackedFile(of frame: Frame, appBinaries: [String], symbolless: [String]) -> DebugID? {
  guard case .native(let native) = frame, isAppOwn(frame, appBinaries: appBinaries),
    !symbolless.contains(binaryName(native.binary))
  else {
    return nil
  }
  return native.naming.lacked
}

private func lackedMapping(_ frame: Frame) -> DebugID? {
  guard case .java(let java) = frame else { return nil }
  return java.naming.lacked
}

extension Naming {
  fileprivate var lacked: DebugID? {
    switch self {
    case .noSymbolFile(let id), .unreadable(let id): id
    case .asSent, .named, .unnamed: nil
    }
  }
}

/// A Java frame is never told apart: R8 moves an app's classes out of its package. A Swift site is the app's.
func isAppOwn(_ frame: Frame, appBinaries: [String]) -> Bool {
  switch frame {
  case .java: false
  case .native(let native): isAppOwn(binary: native.binary, appBinaries: appBinaries)
  case .source: true
  }
}

/// A binary the app ships: one its launch listed (iOS), or one inside its APK (Android).
public func isAppOwn(binary: String, appBinaries: [String]) -> Bool {
  appBinaries.contains(binary) || binary.hasPrefix("/data/app/")
}

/// A frame its symbol file names nothing at, or a platform's the unwinder gave no name, is its binary and offset.
private func signature(_ frame: Frame) -> String {
  switch frame {
  case .java(let java): "\(java.className).\(java.method)"
  case .native(let native):
    native.function ?? "\(binaryName(native.binary))+\(native.offset)"
  case .source(let source): "\(source.fileID) \(source.function)"
  }
}

/// The debug ids of the app's own its frames named, sorted: an R8 mapping's, and a native frame's binary when the app
/// ships it, with that binary's file name. A system library's never: no upload can answer it; nor a declared
/// symbol-less binary's, which waits for none.
public func appDebugIDs(of resolved: Resolved, appBinaries: [String], symbolless: [String])
  -> [NamedDebugID]
{
  Set(
    resolved.exceptions.flatMap(\.frames).compactMap { frame -> NamedDebugID? in
      switch frame {
      case .java(let java):
        return java.naming.debugID.map { NamedDebugID($0, binary: nil) }
      case .native(let native):
        let name = binaryName(native.binary)
        guard isAppOwn(frame, appBinaries: appBinaries), !symbolless.contains(name) else {
          return nil
        }
        return native.naming.debugID.map { NamedDebugID($0, binary: name) }
      case .source:
        return nil
      }
    }
  ).sorted()
}

extension Naming {
  var debugID: DebugID? {
    switch self {
    case .asSent: nil
    case .named(let id), .unnamed(let id), .unreadable(let id), .noSymbolFile(let id): id
    }
  }
}
