#!/bin/sh
# Add a dynamically linked Alpine BusyBox and musl to the smoke initramfs.
set -eu

[ "$#" -eq 0 ] || { echo "Usage: $0" >&2; exit 2; }
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$here/../../build/multikernel/linux
image=alpine@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf
cd "$out"
exec 9> .build.lock
flock -n 9 || { echo "Linux guest build or boot is already running" >&2; exit 1; }
sha256sum --check --strict SHA256SUMS
[ "$(docker image inspect --format '{{.Architecture}}' "$image")" = amd64 ] ||
    { echo "The pinned Alpine amd64 image is required in the local Docker cache" >&2; exit 1; }
files=$(mktemp -d alpine.XXXXXXXX)
trap 'rm -rf "$files"' 0
rm -f ALPINE_SHA256SUMS
# Select runtime binaries only. Use a local image and isolate the export from the network.
docker run --pull=never --network none --read-only --cap-drop=ALL --rm "$image" \
    tar -c -C / bin/busybox lib/ld-musl-x86_64.so.1 > "$files/runtime.tar"
tar -xf "$files/runtime.tar" --directory="$files" --no-same-owner
readelf -l "$files/bin/busybox" | grep -Fq '[Requesting program interpreter: /lib/ld-musl-x86_64.so.1]'

cat > "$files/runtime.list" <<LIST
dir /bin 0755 0 0
dir /lib 0755 0 0
file /bin/busybox $files/bin/busybox 0755 0 0
file /lib/ld-musl-x86_64.so.1 $files/lib/ld-musl-x86_64.so.1 0755 0 0
slink /lib/libc.musl-x86_64.so.1 ld-musl-x86_64.so.1 0777 0 0
LIST
cat initramfs.cpio > "$files/initramfs.cpio"
usr/gen_init_cpio -t 0 "$files/runtime.list" >> "$files/initramfs.cpio"
mv "$files/initramfs.cpio" alpine-initramfs.cpio
printf '%s\n' "$image" > alpine-image.txt
sha256sum initramfs.cpio alpine-initramfs.cpio alpine-image.txt > ALPINE_SHA256SUMS
