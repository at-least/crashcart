# Every command a person or an agent runs on the whole repository, run from here. The gate's logic is Swift,
# server/Gate's `gate`; scripts/ holds the release build's and the tombstone's commands.
.PHONY: test format generate linux release-check gate

# SwiftPM's native build system, deprecated: an edit rebuilds in seconds (server/SPEC.md section 8)
package = --package-path server/Gate --build-system native

# the gate: the server's part, then the Kotlin SDK's on Linux or the Swift SDK's on macOS. A failing check or build
# ends it; every test step past those runs, and the last line names each that failed. Before each commit, every check
# and the test steps that read a path changed since the last commit every step passed for (a change under server/Gate
# runs them all); with all=1, after several commits and before a release or a tag, every step, its pass recorded
test: gate
	server/Gate/.build/debug/gate test$(if $(all), --all)

# rewrites the layout of the Swift and, on lab, of the Kotlin
format: gate
	server/Gate/.build/debug/gate format

# writes the API's code from sdk/swift/Schema/v1, and the tombstone's from Android's tombstone.proto when what it is
# generated from changed (that one needs protoc and the network)
generate:
	swift run --package-path server/Gate GenerateAPI
	scripts/tombstone-fresh.sh || scripts/tombstone-proto.sh

# the binary the box runs, bin/crashcart-linux-amd64, built and then started once on a database its init made; not
# part of `test`, which builds the debug configuration alone: a release build after a change takes 20 s to 4 minutes
linux: gate
	scripts/release-build.sh
	server/Gate/.build/debug/gate release-smoke

# what RUNBOOK.md asks before the binary is copied to the box: `linux`, then the same run alone in a bare Debian 13
# container holding only debian/packages.txt's run section (Docker, and Debian's mirror for them)
release-check: linux
	server/Gate/.build/debug/gate release-smoke --in-debian

gate:
	swift build $(package) --product gate
