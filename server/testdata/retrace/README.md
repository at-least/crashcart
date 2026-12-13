# retrace's cases and reference answers

`cases/<name>/` holds a mapping (`mapping.txt`), an obfuscated stack trace as a JVM prints one (`stack.txt`), and
what R8's own `retrace` printed for the two (`retraced.txt`, written by `record-retrace.sh` with the Android SDK's
cmdline-tools; `retrace-version.txt` says which). The server's RetraceTests read the three and need no Java:
`stacksRetraceAsR8RetraceDoes` retraces each stack and compares. Where Retrace answers otherwise than
R8's, the test names the case and why, and the case's `differs.txt` holds what Retrace answers there.

The cases named `rp-…` are the mappings and traces of getsentry/rust-proguard 5.10.4's tests (`tests/*.rs`,
`tests/res/`), whose `tests/r8-*.rs` are in turn taken from R8's retrace test suite; both are BSD-3-Clause
(THIRD_PARTY_NOTICES.md at the repository's root). `synthesized` and `two-mappings/` are written here.
