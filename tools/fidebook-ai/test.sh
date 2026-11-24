#!/bin/sh
# Host-side FideBook AI checks. Uses the installed JDK, needs no Android SDK,
# network, emulator or signing key.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
src="$here/src/org/fidebookos/ai"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if [ -n "${JAVA_HOME:-}" ] && [ -x "$JAVA_HOME/bin/javac" ]; then
    javac="$JAVA_HOME/bin/javac"
    java="$JAVA_HOME/bin/java"
else
    javac=$(command -v javac || true)
    java=$(command -v java || true)
    if [ -z "$javac" ]; then
        for candidate in "$HOME"/.local/buildtools/jdk-*/bin/javac; do
            [ -x "$candidate" ] || continue
            javac=$candidate
            java=${candidate%javac}java
            break
        done
    fi
fi
[ -n "$javac" ] && [ -n "$java" ] || {
    echo "FAIL: need a JDK (set JAVA_HOME); java alone cannot compile the tests" >&2
    exit 1
}

"$javac" --release 8 -Xlint:all -Werror -d "$work" "$src/Connection.java" \
    "$here/test/org/fidebookos/ai/ConnectionTest.java"
"$java" -cp "$work" org.fidebookos.ai.ConnectionTest

expect_error() {
    name=$1
    needle=$2
    shift 2
    if output=$("$@" 2>&1); then
        echo "FAIL: $name unexpectedly succeeded" >&2
        exit 1
    fi
    case $output in
        *"$needle"*) ;;
        *) echo "FAIL: $name did not mention [$needle]: $output" >&2; exit 1 ;;
    esac
    echo "PASS: $name"
}

# Build script must stay shell-clean and use a resolvable JDK path.
sh -n "$here/build.sh"
echo "PASS: build.sh syntax"

# The APK source set must not grow Android-only imports in the tested class.
if grep -q '^import android\.' "$src/Connection.java"; then
    echo "FAIL: Connection.java imports Android" >&2
    exit 1
fi
echo "PASS: Connection.java is Android-free"

# Compile the Android sources only when a platform jar is present.
sdk=${ANDROID_HOME:-"$HOME/Android/Sdk"}
platform=${FIDEBOOK_AI_PLATFORM:-"$sdk/platforms/android-36/android.jar"}
if [ -f "$platform" ]; then
    mkdir -p "$work/android"
    "$javac" --release 8 -Xlint:all -Werror -classpath "$platform" -d "$work/android" \
        "$src"/*.java
    echo "PASS: Android sources compile"
else
    echo "SKIP: Android sources (no android.jar at $platform)"
fi
