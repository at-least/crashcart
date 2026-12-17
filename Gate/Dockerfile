# What vigil's Linux gate runs in (OneGate's `gate test --all`): Debian 13, as lab and the box are, with Swift.
FROM swift:6.4.3-trixie

# in this order: what OneGate fetches its pinned tools with; what the server's build links and its tests run (zlib's
# headers, RUNBOOK.md's queries' sqlite3 CLI, git for the e2e release step's commits); ShellCheck over server/testdata's
# and sdk/testdata's scripts; the JDK the Kotlin SDK, detekt and the Android app build with, and unzip for the Android SDK's zip; the
# system libraries the Android emulator's windowed qemu loads beside its own lib64 (ldd in this image, emulator 37.3.10;
# its headless one needs none); the `# run` section of debian/packages.txt, which the release binary loads
RUN apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -qy --no-install-recommends \
    ca-certificates curl \
    git sqlite3 zlib1g-dev \
    shellcheck \
    openjdk-21-jdk-headless unzip \
    libdbus-1-3 libdrm2 libnss3 libpng16-16t64 libpulse0 libxi6 libxkbfile1 \
    libc6 libgcc-s1 libstdc++6 zlib1g \
    && rm -rf /var/lib/apt/lists/*

# The Android SDK: Google's command-line tools 24.0 (the zip's sha1 is the one Google's repository2-3.xml gives), then
# their sdkmanager, which checks each package it fetches, for what sdk/android and e2e/android build with (compileSdk 37,
# the newest build-tools, which e2e/android/release.sh reads, and AGP 9.4's own 36.0.0, which it would fetch at build
# time without it, the e2e app's NDK) and what e2e/android/emulator.sh runs (the emulator, android-34's image);
# sdkmanager takes no version for the emulator, so it is the newest of the day, as GitHub's machine's is
ENV ANDROID_HOME=/opt/android-sdk
RUN set -eu; \
    curl -fsSL https://dl.google.com/android/repository/commandlinetools-linux-17093898_latest.zip -o /tmp/tools.zip; \
    echo "c71a5ad028f8cd0ed744b0876beb0007f93d082a7ba3e215685bb2b6420da9d3  /tmp/tools.zip" | sha256sum --check --quiet; \
    mkdir -p "$ANDROID_HOME/cmdline-tools"; \
    unzip -q /tmp/tools.zip -d "$ANDROID_HOME/cmdline-tools"; \
    mv "$ANDROID_HOME/cmdline-tools/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"; \
    rm /tmp/tools.zip; \
    yes | "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --licenses >/dev/null; \
    "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --install \
      "platform-tools" "platforms;android-37.0" "build-tools;37.0.0" "build-tools;36.0.0" "ndk;29.0.14206865" \
      "emulator" "system-images;android-34;google_apis;x86_64" >/dev/null; \
    chmod -R a+rwX "$ANDROID_HOME"

# the emulator runs under KVM
LABEL onegate.devices="/dev/kvm"
