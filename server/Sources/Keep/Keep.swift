/// A group's first reports in each release keep their bodies: new_error and the brief's first sample read them.
public let keepFirstPerRelease = 3
/// Past those, this many of each hour keep theirs, from an install kept that day: the brief's newest samples.
public let keepPerHour = 2
/// A project's first installs of a day keep their lines and bodies, so a sample ends with its install's last lines.
public let keepInstallsPerDay = 100

/// Whether an error's body is kept, from the counts with it counted: `reportsInRelease` is its group's reports in
/// its release, and `keptThisHour` its group's bodies kept this hour; for an unsymbolicated error, which has no
/// group, they count its release's unsymbolicated errors.
public func keepsBody(reportsInRelease: Int, installKept: Bool, keptThisHour: Int) -> Bool {
  reportsInRelease <= keepFirstPerRelease || (installKept && keptThisHour < keepPerHour)
}

/// Whether an install's lines and bodies are kept today.
public func keepsInstall(alreadyKept: Bool, keptToday: Int) -> Bool {
  alreadyKept || keptToday < keepInstallsPerDay
}
