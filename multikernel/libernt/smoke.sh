#!/bin/sh
# Observe AMD64 NT kernel execution from the read-only upstream boot CD.
set -eu
umask 077
export LC_ALL=C

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
workspace=$root/build/multikernel
iso_dir=$root/third_party/libernt/output-Clang-amd64-debug-docker
qemu=${QEMU_SYSTEM_X86_64:-qemu-system-x86_64}

fail() { echo "$*" >&2; exit 1; }
[ "$#" -eq 0 ] || fail "Usage: $0"
[ "$(uname -m)" = x86_64 ] || fail "The smoke test requires an x86-64 host"
[ -c /dev/kvm ] && [ -r /dev/kvm ] && [ -w /dev/kvm ] || fail "/dev/kvm is unavailable"
command -v "$qemu" >/dev/null || fail "Missing QEMU executable: $qemu"
[ -d "$iso_dir" ] || fail "Build the LiberNT boot CD first"
exec 9> "$workspace/.libernt.lock"
flock -n 9 || fail "LiberNT build or boot is already running"
cd "$iso_dir"
[ -f bootcd.iso ] && [ ! -L bootcd.iso ] || fail "Expected a regular bootcd.iso"
[ -f bootcd.iso.sha256 ] || fail "Build the verified LiberNT boot CD first"
sha256sum --check --strict bootcd.iso.sha256
awk '$1 == "MemAvailable:" && $2 >= 2097152 {ok = 1} END {exit !ok}' /proc/meminfo ||
    fail "Need 2 GiB available to start the 1 GiB LiberNT guest"

log=$(mktemp "$workspace/libernt-boot.XXXXXXXX.log")
echo "Boot log: $log"
set -- "$qemu" -machine pc,accel=kvm -cpu host -m 1024M -smp 1 -nodefaults \
    -display none -vga std -monitor none -serial stdio -nic none -no-reboot \
    -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
    -boot order=d -drive if=ide,index=2,file=bootcd.iso,format=raw,media=cdrom,readonly=on
if [ -n "${QEMU_DATA_DIR:-}" ]; then set -- "$@" -L "$QEMU_DATA_DIR"; fi
if [ -n "${QEMU_VGA_DIR:-}" ]; then set -- "$@" -L "$QEMU_VGA_DIR"; fi
if [ -n "${QEMU_BIOS:-}" ]; then set -- "$@" -bios "$QEMU_BIOS"; fi

status=0
(ulimit -f 8192; timeout --kill-after=3s 60s "$@") > "$log" 2>&1 || status=$?
[ "$status" -eq 0 ] || [ "$status" -eq 124 ] || { tail -30 "$log" >&2; fail "QEMU launch failed"; }
grep -aEq 'KeStartAllProcessors: started [0-9]+ processor|Pcr = .* Gdt = .* Idt = .* Tss = ' "$log" ||
    { tail -30 "$log" >&2; fail "No AMD64 kernel execution marker in serial output"; }
echo "FIDEBOOK_LIBERNT_KERNEL_BOOT_OBSERVED"
