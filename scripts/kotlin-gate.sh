#!/usr/bin/env bash
# The Kotlin SDK's gate, on lab (Linux, the Android SDK at $ANDROID_HOME): ktfmt
# in the Kotlin coding conventions' style (4-space indent, 100 columns) for layout
# and import order, detekt for every rule (sdk/android/detekt.yml), the compiler
# with every warning an error, and the SDK's unit tests.
# `format` (`make format`) rewrites the layout instead, with ktfmt.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-steps.sh
sdk=sdk/android

# The tools are jars run by java, each fetched once at its pinned version and
# checked against its sha256 before it is kept; nothing of them is in the repo
# or in the SDK's build.gradle, which an app's build reads.
tools="${XDG_CACHE_HOME:-$HOME/.cache}/crashcart-gate"
fetch() { # file url sha256
  if [ ! -f "$tools/$1" ]; then
    mkdir -p "$tools"
    part="$(mktemp "$tools/$1.XXXXXX")"
    curl -fsSL -o "$part" "$2" || { rm -f "$part"; exit 1; }
    if [ "$(sha256sum "$part" | cut -d' ' -f1)" != "$3" ]; then
      rm -f "$part"
      echo "kotlin-gate: $2 is not the file its sha256 names" >&2
      exit 1
    fi
    mv "$part" "$tools/$1"
  fi
}
# ktfmt's jar, not its Gradle plugin: an app takes the SDK as a source
# dependency, so a plugin in build.gradle would be resolved in the app's build
fetch ktfmt-0.65.1-with-dependencies.jar \
  https://github.com/Kotlin/ktfmt/releases/download/v0.65.1/ktfmt-0.65.1-with-dependencies.jar \
  97caf2a7f78fe4d129e96b53d6df238d00540c2fc35cb930a86548ebfeb36da1
fetch detekt-cli-1.23.8-all.jar \
  https://github.com/detekt/detekt/releases/download/v1.23.8/detekt-cli-1.23.8-all.jar \
  2ce2ff952e150baf28a29cda70a363b0340b3e81a55f43e51ec5edffc3d066c1
# the standard library of the Kotlin detekt 1.23.8 embeds: given the build's
# newer one, detekt resolves no standard library call and every rule that
# needs one (println, exitProcess) is silent, with no error
# the SDK's one dependency, at build.gradle's version, so detekt resolves its annotations and types
serialization=1.9.0
grep -q "'org.jetbrains.kotlinx:kotlinx-serialization-json:$serialization'" "$sdk/build.gradle" || {
  echo "kotlin-gate: $sdk/build.gradle takes no kotlinx-serialization-json $serialization: give this script its version" >&2
  exit 1
}
maven=https://repo1.maven.org/maven2/org/jetbrains/kotlinx
fetch kotlinx-serialization-core-jvm-$serialization.jar \
  $maven/kotlinx-serialization-core-jvm/$serialization/kotlinx-serialization-core-jvm-$serialization.jar \
  1f0afa172110e45a7231ef1b44ae8fd84c1ebaff96f3fc3ad68ef8c48120b59c
fetch kotlinx-serialization-json-jvm-$serialization.jar \
  $maven/kotlinx-serialization-json-jvm/$serialization/kotlinx-serialization-json-jvm-$serialization.jar \
  d94cc34cae39246a1af74fda63f9c4812ce12216ef641d5fa3bbbb539a6922d8
fetch kotlin-stdlib-2.0.21.jar \
  https://repo1.maven.org/maven2/org/jetbrains/kotlin/kotlin-stdlib/2.0.21/kotlin-stdlib-2.0.21.jar \
  f31cc53f105a7e48c093683bbd5437561d1233920513774b470805641bedbc09

# A *.generated.kt file is OneRPC's output (src/main/java/crashcart/sdk/api/Api.generated.kt, from sdk/api/), in
# OneRPC's own layout: ktfmt does not read it and detekt reports nothing of it (detekt.yml), as OneRPC's tests hold
# its code and the server's gate holds it to what the schema generates.
written="$(cd "$sdk" && find src -name '*.kt' ! -name '*.generated.kt' | sort)"
ktfmt() { # options
  # shellcheck disable=SC2086 # the files, split here
  (cd "$sdk" && java -jar "$tools/ktfmt-0.65.1-with-dependencies.jar" --kotlinlang-style "$@" $written)
}
if [ "${1:-}" = format ]; then
  # one pass can leave a file the next pass changes again
  for _ in 1 2 3 4; do
    if ktfmt --set-exit-if-changed; then
      exit
    fi
  done
  echo "kotlin-gate: ktfmt still changed a file on its fourth pass" >&2
  exit 1
fi
if ! ktfmt --dry-run --set-exit-if-changed; then
  echo "kotlin-gate: ktfmt would change the files above: make format rewrites them" >&2
  exit 1
fi

# The classpath gives detekt the types its type-resolving rules read (!!, a
# platform type, println): without it they are silent, with no error. Its
# stdlib is that of detekt's own compiler, 2.0.21: a newer one, though it
# holds kotlin.time.Instant, is misread, and its rules then call reachable
# code unreachable.
# The platform is the one build.gradle's compileSdk names.
compile_sdk="$(sed -n 's/^ *compileSdk *= *\([0-9][0-9]*\) *$/\1/p' "$sdk/build.gradle")"
: "${compile_sdk:?kotlin-gate: no compileSdk in $sdk/build.gradle}"
android_jar="${ANDROID_HOME:?kotlin-gate: ANDROID_HOME is the Android SDK}/platforms/android-$compile_sdk.0/android.jar"
detekt() { # source dir
  java -jar "$tools/detekt-cli-1.23.8-all.jar" --input "$1" \
    --config "$sdk/detekt.yml" --build-upon-default-config \
    --classpath "$android_jar:$tools/kotlin-stdlib-2.0.21.jar:$tools/kotlinx-serialization-core-jvm-$serialization.jar:$tools/kotlinx-serialization-json-jvm-$serialization.jar" \
    --jvm-target 17
}
detekt "$sdk/src"
# The failure the classpath guards against is silence, so a println planted in
# a copy of the sources must still be reported.
plant="$(mktemp -d)"
trap 'rm -rf "$plant"' EXIT
cp -R "$sdk/src" "$plant/"
printf 'package crashcart.sdk\n\ninternal fun gatePlant() {\n    println("plant")\n}\n' >"$plant/src/main/java/crashcart/sdk/GatePlant.kt"
if detekt "$plant/src" >"$plant/detekt.txt" 2>&1 || ! grep -q 'GatePlant\.kt:4:5: .*\[ForbiddenMethodCall\]' "$plant/detekt.txt"; then
  cat "$plant/detekt.txt" >&2
  echo "kotlin-gate: detekt did not report the planted println: its type-resolving rules are silent" >&2
  exit 1
fi

# -Pcrashcart.gate: build.gradle's warnings-as-errors, which an app's build of the SDK has not
"$sdk/gradlew" -p "$sdk" -q -Pcrashcart.gate compileDebugUnitTestSources
test_step unit "$sdk/gradlew" -p "$sdk" -q -Pcrashcart.gate testDebugUnitTest
test_steps_end "ktfmt, detekt (a planted println reported), the compiler's warnings and the SDK's tests clean"
