#!/bin/sh
# Add a pinned Alpine userspace to the smoke initramfs.
set -eu
export LC_ALL=C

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
# Export the distribution files and installed package database. Docker's
# per-container network files and host-mounted pseudofilesystems stay outside.
docker run --pull=never --network none --read-only --cap-drop=ALL --rm "$image" \
    /bin/sh -e -o pipefail -c '
        cd /
        find bin etc home lib media mnt opt root run sbin srv tmp usr var \
            ! -path etc ! -path etc/mtab ! -path etc/hosts \
            ! -path etc/hostname ! -path etc/resolv.conf \
            -print0 | LC_ALL=C sort -z |
            cpio -o -0 -H newc --ignore-devno --renumber-inodes
    ' > "$files/alpine.cpio"
cpio -it --quiet < "$files/alpine.cpio" > "$files/files.txt"
for runtime_file in bin/busybox lib/ld-musl-x86_64.so.1 sbin/apk lib/apk/db/installed; do
    grep -Fxq "$runtime_file" "$files/files.txt" ||
        { echo "Alpine archive is missing $runtime_file" >&2; exit 1; }
done
# Docker stamps /etc and /etc/mtab on every container start.
cat > "$files/etc.list" <<'LIST'
dir /etc 0755 0 0
slink /etc/mtab /proc/self/mounts 0777 0 0
LIST
usr/gen_init_cpio -t 0 "$files/etc.list" > "$files/etc.cpio"
cat initramfs.cpio "$files/etc.cpio" "$files/alpine.cpio" > "$files/initramfs.cpio"
mv "$files/initramfs.cpio" alpine-initramfs.cpio
printf '%s\n' "$image" > alpine-image.txt
sha256sum initramfs.cpio alpine-initramfs.cpio alpine-image.txt > ALPINE_SHA256SUMS
