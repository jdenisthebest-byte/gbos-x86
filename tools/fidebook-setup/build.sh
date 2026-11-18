#!/bin/sh
# Build FideBookOS Material 3 Setup Wizard (usb/branding/app/FideBookSetup.apk) 100% offline.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
mkdir -p "$HERE/out"

docker run --rm --network none -v gbos-swsr:/work -v "$ROOT":/repo:z gbos-radvbuild:latest bash -c "
  set -e
  CXX=/work/android-ndk-r30/toolchains/llvm/prebuilt/linux-x86_64/bin/x86_64-linux-android35-clang++
  STRIP=/work/android-ndk-r30/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip
  \$CXX -std=c++20 -O2 -fPIC -shared -Wall -Wextra -Werror \
    -Wl,-z,max-page-size=16384 -Wl,-soname,libfidebook_setup.so \
    /repo/tools/fidebook-setup/fidebook_setup.cpp \
    -llog -landroid \
    -o /repo/tools/fidebook-setup/out/libfidebook_setup.so
  \$STRIP --strip-unneeded /repo/tools/fidebook-setup/out/libfidebook_setup.so
  chown $(id -u):$(id -g) /repo/tools/fidebook-setup/out/libfidebook_setup.so
"

python3 "$HERE/build_setup_apk.py"
