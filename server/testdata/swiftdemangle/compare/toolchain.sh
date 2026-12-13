# Sourced by the scripts beside it: $version is the Swift on PATH, $toolchain its usr directory as swiftly installs it.
version=$(swift --version 2>&1 | sed -n 's/.*Swift version \([0-9.]*\).*/\1/p' | head -1)
toolchain=$HOME/.local/share/swiftly/toolchains/$version/usr
