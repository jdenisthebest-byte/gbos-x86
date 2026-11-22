#!/bin/sh
# Build the pinned Linux guest and its standalone initramfs entirely offline.
set -eu

[ "$#" -eq 0 ] || { echo "Usage: $0" >&2; exit 2; }

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
source=$(python3 "$here/../source.py" linux-stable)
root=$(CDPATH= cd -- "$here/../.." && pwd)
out=$root/build/multikernel/linux
for tool in gcc ld make bison flex bc perl sha256sum flock; do
    command -v "$tool" >/dev/null || { echo "Missing build tool: $tool" >&2; exit 1; }
done

export LC_ALL=C TZ=UTC
export KBUILD_BUILD_USER=fidebook KBUILD_BUILD_HOST=builder KBUILD_BUILD_VERSION=1
SOURCE_DATE_EPOCH=$(git -C "$source" show -s --format=%ct HEAD)
KBUILD_BUILD_TIMESTAMP=$(date -u -d "@$SOURCE_DATE_EPOCH")
export SOURCE_DATE_EPOCH KBUILD_BUILD_TIMESTAMP
mkdir -p "$out"
cd "$out"
exec 9> .build.lock
flock -n 9 || { echo "Linux guest build or boot is already running" >&2; exit 1; }
rm -f SHA256SUMS

make -C "$source" O="$out" ARCH=x86_64 tinyconfig
sh "$source/scripts/kconfig/merge_config.sh" -m .config "$here/guest.config"
make -C "$source" O="$out" ARCH=x86_64 olddefconfig
while IFS= read -r setting; do
    grep -Fxq "$setting" .config || { echo "Missing kernel setting: $setting" >&2; exit 1; }
done < "$here/guest.config"
make -C "$source" O="$out" ARCH=x86_64 -j "${JOBS:-3}" bzImage

for program in init sample; do
    gcc -Os -nostdlib -static -fno-stack-protector -fno-pie -no-pie -s \
        -I "$source/tools/include/nolibc" "$here/$program.c" -o "$program.elf"
done
cat > initramfs.list <<'LIST'
dir /dev 0755 0 0
nod /dev/console 0600 0 0 c 5 1
dir /proc 0755 0 0
dir /sys 0755 0 0
file /init init.elf 0755 0 0
file /guest-sample sample.elf 0755 0 0
LIST
usr/gen_init_cpio -t "$SOURCE_DATE_EPOCH" initramfs.list > initramfs.cpio
{
    git -C "$source" rev-parse HEAD
    gcc --version | sed -n '1p'
    ld --version | sed -n '1p'
    cat include/config/kernel.release
} > build-info.txt
sha256sum .config vmlinux arch/x86/boot/bzImage initramfs.cpio build-info.txt > SHA256SUMS
