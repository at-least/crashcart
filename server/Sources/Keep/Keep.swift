/// A group's first reports in each release keep their bodies: new_error and the brief's first sample read them.
public let keepFirstPerRelease = 3
/// Past those, this many of each hour keep theirs: the brief's newest samples.
public let keepPerHour = 2

/// Whether an error's body is kept, from the counts with it counted: `reportsInRelease` is its group's reports in
/// its release, and `keptThisHour` its group's bodies kept this hour; for an unsymbolicated error, which has no
/// group, they count its release's unsymbolicated errors.
public func keepsBody(reportsInRelease: Int, keptThisHour: Int) -> Bool {
  reportsInRelease <= keepFirstPerRelease || keptThisHour < keepPerHour
}
