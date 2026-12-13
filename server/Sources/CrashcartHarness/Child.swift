public import Foundation
import Synchronization

// The one way the harness and the acceptance tests run a program: the C library's posix_spawn. Foundation's Process is
// refused by the gate: on Linux (Swift 6.4.3) its `run` lists /proc/self/fd and copies each entry's 256-byte name out
// of readdir's buffer, which reads past the buffer's end once the tests hold about 1,350 descriptors (they reach
// 1,600: it also kept each child's two output files open), a signal 11 whenever the next page is unmapped.

/// Starts `executable` with `arguments` and `environment` (`NAME=value` each) in `folder`, its standard input
/// /dev/null, its standard output the file `output`, written anew, and its standard error `errorOutput` (`output`
/// too when nil), and answers its pid. The child inherits no other descriptor of this process.
func spawn(
  _ executable: String, _ arguments: [String], environment: [String], in folder: String? = nil,
  output: String, errorOutput: String? = nil
) throws(HarnessError) -> pid_t {
  #if canImport(Darwin)
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
  #else
    var actions = unsafe posix_spawn_file_actions_t()
    var attributes = posix_spawnattr_t()
  #endif
  var steps = unsafe [posix_spawn_file_actions_init(&actions), posix_spawnattr_init(&attributes)]
  defer {
    unsafe posix_spawn_file_actions_destroy(&actions)
    unsafe posix_spawnattr_destroy(&attributes)
  }
  let write = O_WRONLY | O_CREAT | O_TRUNC
  unsafe steps.append(posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0))
  unsafe steps.append(posix_spawn_file_actions_addopen(&actions, 1, output, write, 0o644))
  if let errorOutput {
    unsafe steps.append(posix_spawn_file_actions_addopen(&actions, 2, errorOutput, write, 0o644))
  } else {
    unsafe steps.append(posix_spawn_file_actions_adddup2(&actions, 1, 2))
  }
  if let folder {
    #if canImport(Darwin)
      unsafe steps.append(posix_spawn_file_actions_addchdir(&actions, folder))
    #else
      unsafe steps.append(posix_spawn_file_actions_addchdir_np(&actions, folder))
    #endif
  }
  // the child starts with no signal blocked or ignored: the tasks' threads block SIGTERM, and a child that inherited
  // their mask would never see `stop`'s
  var none = sigset_t()
  var every = sigset_t()
  unsafe sigemptyset(&none)
  unsafe sigfillset(&every)
  unsafe steps.append(posix_spawnattr_setsigmask(&attributes, &none))
  unsafe steps.append(posix_spawnattr_setsigdefault(&attributes, &every))
  var flags = POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
  // another test's sockets and files are no business of the child's, and a listening socket it held would outlive
  // its server
  #if canImport(Darwin)
    flags |= POSIX_SPAWN_CLOEXEC_DEFAULT
  #else
    unsafe steps.append(posix_spawn_file_actions_addclosefrom_np(&actions, 3))
  #endif
  unsafe steps.append(posix_spawnattr_setflags(&attributes, Int16(flags)))
  let words = ([executable] + arguments).joined(separator: " ")
  if let failed = steps.first(where: { $0 != 0 }) {
    throw HarnessError(
      description: unsafe "cannot prepare \(words): \(String(cString: strerror(failed)))")
  }
  let argv = unsafe ([executable] + arguments).map { unsafe strdup($0) } + [nil]
  let envp = unsafe environment.map { unsafe strdup($0) } + [nil]
  defer {
    for unsafe pointer in unsafe argv + envp {
      unsafe free(pointer)
    }
  }
  var pid = pid_t()
  let status = unsafe posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
  guard status == 0 else {
    throw HarnessError(
      description: unsafe "cannot start \(words): \(String(cString: strerror(status)))")
  }
  return pid
}

/// How a child ended: a signal's number is never read as an exit status (SIGINT's 2 is the CLI's refusal's too).
public enum ChildEnd: Equatable, Sendable {
  case exited(Int32)
  case signaled(Int32)
}

/// Waits for the child `pid` and answers how it ended.
func reap(_ pid: pid_t) -> ChildEnd {
  var raw: Int32 = 0
  while unsafe waitpid(pid, &raw, 0) == -1 && errno == EINTR {}
  let signal = raw & 0x7f
  return signal == 0 ? .exited((raw >> 8) & 0xff) : .signaled(signal)
}

/// Runs `executable` with `arguments` in `folder` to its end, on the calling thread, and answers how it ended and
/// its output, its standard error with it.
public func run(
  _ executable: String, _ arguments: [String], environment: [String], in folder: URL
) throws -> (end: ChildEnd, text: String) {
  let output = FileManager.default.temporaryDirectory.appending(
    path: "crashcart-run-\(UUID().uuidString).out")
  defer { try? FileManager.default.removeItem(at: output) }
  let pid = try spawn(
    executable, arguments, environment: environment, in: folder.path, output: output.path)
  return (reap(pid), try String(contentsOf: output, encoding: .utf8))
}

/// A child process the harness started, and its end.
final class Child: Sendable {
  private let pid: pid_t
  /// How it ended, once it has been reaped: until then the pid is this child's, and a signal reaches no other.
  private let ended = Mutex<ChildEnd?>(nil)
  private let ends: AsyncStream<ChildEnd>

  init(
    _ executable: String, _ arguments: [String], environment: [String], output: String,
    errorOutput: String
  ) throws(HarnessError) {
    let pid = try spawn(
      executable, arguments, environment: environment, output: output, errorOutput: errorOutput)
    self.pid = pid
    let (ends, continuation) = AsyncStream<ChildEnd>.makeStream()
    self.ends = ends
    // a thread of its own: waiting blocks, and the tasks' pool has a thread a core
    Thread.detachNewThread { [self] in
      // waits without reaping, so the pid stays the child's until the lock is held
      var info = unsafe siginfo_t()
      while unsafe waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1 && errno == EINTR {}
      let end = ended.withLock { ended in
        let end = reap(pid)
        ended = end
        return end
      }
      continuation.yield(end)
      continuation.finish()
    }
  }

  var isRunning: Bool {
    ended.withLock { $0 == nil }
  }

  /// How it ended; nil when the waiting task was cancelled first.
  var end: ChildEnd? {
    get async {
      for await end in ends {
        return end
      }
      return ended.withLock { $0 }
    }
  }

  /// Asks it to end with SIGTERM, and waits until it has.
  func stop() async {
    ended.withLock { ended in
      if ended == nil {
        kill(pid, SIGTERM)
      }
    }
    _ = await end
  }
}
