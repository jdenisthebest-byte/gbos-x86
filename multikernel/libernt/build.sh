#!/bin/sh
# Build unmodified LiberNT AMD64 debug sources in an offline namespace.
set -eu
[ "$#" -eq 0 ] || { echo "Usage: $0" >&2; exit 2; }
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
source=$(python3 "$here/../source.py" libernt)
workspace=$root/build/multikernel
rosbe=${ROSBE_DIR:-$workspace/rosbe}
output=output-Clang-amd64-debug-docker
archive=$workspace/directx-headers-v1.619.1.tar.gz
[ -x "$rosbe/llvm/bin/clang" ] &&
    [ -f "$rosbe/llvm/src/llvm-project/runtimes/CMakeLists.txt" ] ||
    { echo "RosBE LLVM and its runtime sources are required in $rosbe/llvm" >&2; exit 1; }
mkdir -p "$workspace"
exec 9> "$workspace/.libernt.lock"
flock -n 9 || { echo "LiberNT build is already running" >&2; exit 1; }
printf '%s  %s\n' 6193774904c940eebb9b0c51b816b93dd776cfeb25a951f0f4a58f22387e5008 "$archive" |
    sha256sum --check --strict
rm -f "$source/$output/bootcd.iso.sha256"
headers_cache=$source/$output/dll/opengl/mesa_gallium/mesa-source/directx-headers-prefix/src
mkdir -p "$headers_cache"
cp "$archive" "$headers_cache/v1.619.1.tar.gz"

# Use the upstream product switches. The embedded Linux GPU renderer and Wine
# payloads would bring additional downloads into this isolated NT baseline.
# MESA_GALLIUM_FROM_SOURCE is an upstream option that defaults ON in this
# configuration. Its Mesa source build has a header-path check that expects
# libs/zlib/zlib.h under sdk/include/libernt, but this pinned revision only
# ships it under sdk/include/reactos. The Gallium software ICD is optional for
# the NT baseline (no GPU passthrough), so build with the upstream OFF switch
# rather than patching the vendor tree.
bwrap --unshare-net --die-with-parent --ro-bind / / --bind "$root" "$root" \
    --dev /dev --proc /proc --tmpfs /tmp --tmpfs /opt \
    --ro-bind "$rosbe" /opt/rosbe --chdir "$source" \
    --setenv ROSBE_DOCKER_ACTIVE 1 sh -eu -c '
        ./configure.sh --no-feeds-update -DENABLE_LXGPU=OFF \
            -DMESA_GALLIUM_FROM_SOURCE=OFF \
            -DPREINSTALL_WINE_MONO=OFF -DPREINSTALL_WINE_GECKO=OFF
        ninja -C "$1" -j "$2" submodules
        ninja -C "$1" -j "$2" bootcd
    ' sh "$output" "${JOBS:-3}"

cd "$source/$output"
sha256sum bootcd.iso > bootcd.iso.sha256
