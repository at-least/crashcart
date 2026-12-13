import Foundation

/// Runs `body` while holding this machine's lock `name`, which one taker holds at a time, in this process or another.
/// It is an flock on a path under /tmp, which no checkout and no session's temporary folder owns, so the kernel
/// releases it however its holder ends. A wait is said once on standard error, with what the holder wrote: its pid and
/// `holder`.
public func withMachineLock<T>(
  _ name: String, holder: String, _ body: () async throws -> T
) async throws -> T {
  let path = "/tmp/crashcart-\(name).lock"
  let descriptor = unsafe open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o666)
  guard descriptor >= 0 else {
    throw HarnessError(
      description: unsafe "cannot open \(path): \(String(cString: strerror(errno)))")
  }
  defer { close(descriptor) }
  var hasSaidTheWait = false
  // never a blocking flock: it would hold one of the tasks' threads, a core's worth, for another run's minutes
  while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
    guard errno == EWOULDBLOCK || errno == EINTR else {
      throw HarnessError(
        description: unsafe "cannot lock \(path): \(String(cString: strerror(errno)))")
    }
    if !hasSaidTheWait {
      let who = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
      FileHandle.standardError.write(
        Data(
          "waiting for \(path), held by \(who.isEmpty ? "a run that named nothing" : who)\n".utf8))
      hasSaidTheWait = true
    }
    try await Task.sleep(for: .milliseconds(200))
  }
  defer { flock(descriptor, LOCK_UN) }
  let words = Array("pid \(getpid()), \(holder)".utf8)
  guard ftruncate(descriptor, 0) == 0,
    unsafe pwrite(descriptor, words, words.count, 0) == words.count
  else {
    throw HarnessError(
      description: unsafe "cannot write \(path): \(String(cString: strerror(errno)))")
  }
  return try await body()
}
