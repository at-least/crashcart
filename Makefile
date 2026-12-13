# Every command a person or an agent runs on the whole repository; scripts/ holds what they do, and is run from here.
.PHONY: test format generate linux release-check

# what each machine's tools can run: the Swift SDK's gate is macOS's (MetricKit), the Kotlin SDK's is lab's
ifeq ($(shell uname),Darwin)
sdk_gate = scripts/swift-gate.sh
else
sdk_gate = scripts/kotlin-gate.sh
endif

# this machine's whole gate: the server's, then its SDK's. A failing check or build ends it; every test step past those
# runs, and the last line names each that failed
test:
	scripts/gate-test.sh
	scripts/gate.sh scripts/server-gate.sh $(sdk_gate)

# rewrites the layout of the Swift and, on lab, of the Kotlin
format:
	scripts/swift-format.sh format
ifneq ($(shell uname),Darwin)
	scripts/kotlin-gate.sh format
endif

# writes the API's code from sdk/api, and the tombstone's from Android's tombstone.proto when what it is generated from
# changed (that one needs protoc and the network)
generate:
	swift run --package-path server/Gate GenerateAPI
	scripts/tombstone-fresh.sh || scripts/tombstone-proto.sh

# the binary the box runs, bin/crashcart-linux-amd64, built and then started once on a database its init made; not
# part of `test`, which builds the debug configuration alone: a release build after a change takes 20 s to 4 minutes
linux:
	scripts/release-build.sh
	scripts/release-smoke.sh bin/crashcart-linux-amd64

# what RUNBOOK.md asks before the binary is copied to the box: `linux`, then the same run alone in a bare Debian 13
# container holding only debian/packages.txt's run section (Docker, and Debian's mirror for them)
release-check: linux
	scripts/release-smoke.sh --in-debian bin/crashcart-linux-amd64
