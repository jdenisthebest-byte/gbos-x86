#!/bin/sh
# Build using an installed Android SDK and JDK. Signing requires a stable local key.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
sdk=${ANDROID_HOME:-"$HOME/Android/Sdk"}
platform=${FIDEBOOK_AI_PLATFORM:-"$sdk/platforms/android-36/android.jar"}
tools=${FIDEBOOK_AI_BUILD_TOOLS:-"$sdk/build-tools/36.0.0"}
if [ -n "${JAVA_HOME:-}" ] && [ -x "$JAVA_HOME/bin/javac" ]; then
    :
else
    javac_path=$(command -v javac || true)
    if [ -z "$javac_path" ]; then
        for candidate in "$HOME"/.local/buildtools/jdk-*/bin/javac; do
            [ -x "$candidate" ] && javac_path=$candidate && break
        done
    fi
    [ -n "$javac_path" ] || { echo "need a JDK (set JAVA_HOME); java alone cannot compile" >&2; exit 1; }
    JAVA_HOME=${javac_path%/bin/javac}
fi
javac="$JAVA_HOME/bin/javac"
jar_tool="$JAVA_HOME/bin/jar"
export JAVA_HOME
export PATH="$JAVA_HOME/bin:$PATH"
key=${FIDEBOOK_AI_SIGNING_KEY:-"${XDG_DATA_HOME:-$HOME/.local/share}/fidebookos/ai-signing.pem"}
cert=${FIDEBOOK_AI_SIGNING_CERT:-"${key%.pem}.crt"}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
umask 077
if [ ! -f "$key" ] && [ ! -f "$cert" ]; then
    mkdir -p "$(dirname "$key")" "$(dirname "$cert")"
    openssl req -new -x509 -nodes -newkey rsa:3072 -days 7300 -subj '/CN=FideBook AI/' \
        -keyout "$key" -out "$cert"
fi
mkdir "$work/classes" "$work/dex" "$work/res" "$work/res/drawable"
cp "$repo/usb/branding/fidebookos-logo-alpha.png" "$work/res/drawable/fidebook.png"
"$javac" --release 8 -classpath "$platform" -d "$work/classes" "$here"/src/org/fidebookos/ai/*.java
"$jar_tool" cf "$work/classes.jar" -C "$work/classes" .
"$tools/d8" --release --min-api 28 --lib "$platform" --output "$work/dex" "$work/classes.jar"
"$tools/aapt2" compile --dir "$work/res" -o "$work/res.zip"
"$tools/aapt2" link -I "$platform" --manifest "$here/AndroidManifest.xml" \
    -o "$work/resources.apk" "$work/res.zip"
(cd "$work/dex" && zip -q "$work/resources.apk" classes.dex)
"$tools/zipalign" -p -f 4 "$work/resources.apk" "$work/aligned.apk"
openssl pkcs8 -in "$key" -topk8 -nocrypt -outform DER -out "$work/key.pk8"
"$tools/apksigner" sign --key "$work/key.pk8" --cert "$cert" \
    --min-sdk-version 28 --v1-signing-enabled true --v2-signing-enabled true \
    --v3-signing-enabled false --out "$work/FideBookAI.apk" "$work/aligned.apk"
"$tools/apksigner" verify --min-sdk-version 28 "$work/FideBookAI.apk"
install -m 644 "$work/FideBookAI.apk" "${1:-$repo/usb/branding/app/FideBookAI.apk}"
