# MetricKit payloads from an iPhone

Recorded on an iPhone SE (iPhone12,8) by probe apps built here; the probes are vigil's own, so their payloads
name no one's app. They were recorded while vigil was named crashcart, so the payloads, the stack-overflow probe's
source and its DWARF file say `app.crashcart.mxprobe` and `CrashcartSDK`; they are recorded bytes and stay as they are. Each payload is `jsonRepresentation()` as the subscriber received it, its
`regionFormat` alone changed, and each probe's DWARF file is its dSYM's, found by the LC_UUID its frames name, with the
folders it was built in overwritten in place by `/build/…` padded to the same length.

- `crash-diagnostic.json`: a write through null (iOS 26.5.2), from `MXProbe.swift.txt`; its frames are named by
  `MXProbe.dwarf` (3aa44474-…).
- `stack-overflow-diagnostic.json`: unbounded recursion on the main thread (iOS 26.5.2), from
  `MXProbe-stack-overflow.swift.txt` launched with `recurse`; named by `MXProbe-stack-overflow.dwarf` (7ab9048e-…).
  About 9,200 frames of `recurse` (0x70 bytes each, a 1008 KiB stack) were on the thread; MetricKit kept its 7
  innermost and 20 outermost, with no marker, and the fault address lies in the stack guard. `recurse` is
  `@_optimize(none)`: optimized, it became a loop that MetricKit reported as a `cpuExceptionDiagnostic` after 90 s.
