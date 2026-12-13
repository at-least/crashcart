.PHONY: linux release-check test

# the binary the box runs, bin/crashcart-linux-amd64, built and then started once on a database its init made; not
# part of `test`, which builds the debug configuration alone: a release build after a change takes 20 s to 4 minutes
linux:
	scripts/release-build.sh
	scripts/release-smoke.sh bin/crashcart-linux-amd64

# what RUNBOOK.md asks before the binary is copied to the box: `linux`, then the same run alone in a bare Debian 13
# container holding only debian/packages.txt's run section (Docker, and Debian's mirror for them)
release-check: linux
	scripts/release-smoke.sh --in-debian bin/crashcart-linux-amd64

# the server's gate, then the Kotlin SDK's (the Swift SDK's is the mini's: scripts/swift-gate.sh). A failing check or
# build ends it; every test step past those runs, and the last line names each that failed
test:
	scripts/gate-test.sh
	scripts/gate.sh scripts/server-gate.sh scripts/kotlin-gate.sh
