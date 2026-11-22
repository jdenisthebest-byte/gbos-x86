#!/bin/sh
# Headless, hardware-accelerated development smoke test.
set -eu
umask 077
export LC_ALL=C

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$here/../../build/multikernel/linux
qemu=${QEMU_SYSTEM_X86_64:-qemu-system-x86_64}

fail() { echo "$*" >&2; exit 1; }
case "$#:${1:-}" in
    0:) with_alpine=0 ;;
    1:--alpine) with_alpine=1 ;;
    *) fail "Usage: $0 [--alpine]" ;;
esac
[ "$(uname -m)" = x86_64 ] || fail "The smoke test requires an x86-64 host"
[ -c /dev/kvm ] && [ -r /dev/kvm ] && [ -w /dev/kvm ] || fail "/dev/kvm is unavailable"
command -v "$qemu" >/dev/null || fail "Missing QEMU executable: $qemu"
[ -d "$out" ] || fail "Build the Linux guest first"
cd "$out"
exec 9> .build.lock
flock -n 9 || fail "Linux guest build or boot is already running"
awk '$1 == "MemAvailable:" && $2 >= 1310720 {ok = 1} END {exit !ok}' /proc/meminfo ||
    fail "Need 1280 MiB available to start the 256 MiB guest"
sha256sum --check --strict SHA256SUMS
if [ "$with_alpine" -eq 1 ]; then sha256sum --check --strict ALPINE_SHA256SUMS; fi
release=$(cat include/config/kernel.release)
host_boot_id=$(cat /proc/sys/kernel/random/boot_id)
logs=$(mktemp -d "$out/smoke.XXXXXXXX")
echo "Boot logs: $logs"

run_guest() {
    name=$1
    extra=$2
    log=$logs/$name.log
    initrd=initramfs.cpio
    console=ttyS0
    if [ "$name" = alpine ]; then initrd=alpine-initramfs.cpio; fi
    if [ "$name" = avf-console ]; then console=hvc0; fi
    set -- "$qemu" -machine pc,accel=kvm -cpu host -m 256M -smp 1 -nodefaults \
        -display none -monitor none -nic none -no-reboot \
        -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
        -kernel arch/x86/boot/bzImage -initrd "$initrd" \
        -append "console=$console panic=1 reboot=k $extra"
    if [ "$console" = hvc0 ]; then
        set -- "$@" -serial none -chardev stdio,id=guest-console -device virtio-serial-pci \
            -device virtconsole,chardev=guest-console
    else
        set -- "$@" -serial stdio
    fi
    if [ -n "${QEMU_DATA_DIR:-}" ]; then
        set -- "$@" -L "$QEMU_DATA_DIR"
    fi
    if [ -n "${QEMU_BIOS:-}" ]; then
        set -- "$@" -bios "$QEMU_BIOS"
    fi
    if [ "$name" = alpine ]; then
        set -- "$@" -drive "if=none,id=fixture,format=raw,readonly=on,file=${logs##*/}/fixture.ext4" \
            -device virtio-blk-pci,drive=fixture -netdev user,id=alpine,restrict=on \
            -device virtio-net-pci,netdev=alpine
    fi
    case "$name" in
        broker-*)
            if (ulimit -f 4096; timeout --kill-after=3s 45s \
                python3 "$here/broker_smoke.py" "$log" "${name#broker-}" "$@"); then
                return
            fi ;;
        *)
            if (ulimit -f 4096; timeout --kill-after=3s 45s "$@") > "$log" 2>&1; then
                return
            fi ;;
    esac
    if [ -f "$log" ]; then tail -25 "$log" >&2; fi
    fail "Guest smoke test failed during $name"
}

check_guest() {
    name=$1
    tr -d '\r' < "$logs/$name.log" > "$logs/$name.txt"
    grep -Fxq "FIDEBOOK_GUEST_ELF_OK" "$logs/$name.txt" || fail "$name did not execute the sample ELF"
    grep -Fxq "FIDEBOOK_GUEST_EXIT code=42" "$logs/$name.txt" || fail "$name did not report exit code 42"
    result=$(awk -v release="$release" '
        $1 == "FIDEBOOK_GUEST_READY" && $2 == "pid=1" && $3 == "release=" release {
            sub(/^boot_id=/, "", $4); print $4
        }' "$logs/$name.txt")
    printf '%s\n' "$result" | grep -Exq '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' ||
        fail "$name did not report the expected kernel release and boot ID"
    [ "$result" != "$host_boot_id" ] || fail "$name reported the host boot ID"
    printf '%s\n' "$result"
}

run_guest first ""
first=$(check_guest first)
run_guest panic "-- inject-panic"
grep -q 'FIDEBOOK_GUEST_FAULT exiting PID 1' "$logs/panic.log" || fail "Guest fault was not injected"
grep -q 'Kernel panic.*Attempted to kill init' "$logs/panic.log" || fail "Guest panic was not observed"
run_guest recovery ""
recovery=$(check_guest recovery)
[ "$first" != "$recovery" ] || fail "Recovery repeated the initial boot ID"
run_guest avf-console "rdinit=/init"
check_guest avf-console >/dev/null
echo "FIDEBOOK_LINUX_HVC_CONSOLE_PASS"
run_guest broker-launch "-- broker"
run_guest broker-replay "-- broker"
run_guest broker-foreign-session "-- broker"
if [ "$with_alpine" -eq 1 ]; then
    mkdir "$logs/fixture"
    printf '%s\n' 'FIDEBOOK_GUEST_DISK_READ_OK' > "$logs/fixture/fixture.txt"
    truncate -s 16M "$logs/fixture.ext4"
    mkfs.ext4 -q -d "$logs/fixture" "$logs/fixture.ext4"
    run_guest alpine "-- alpine"
    tr -d '\r' < "$logs/alpine.log" > "$logs/alpine.txt"
    grep -Fxq "FIDEBOOK_GUEST_DYNAMIC_ELF_OK" "$logs/alpine.txt" ||
        fail "Alpine dynamically linked ELF did not run"
    grep -Fxq "FIDEBOOK_GUEST_APK_QUERY_OK" "$logs/alpine.txt" ||
        fail "Alpine package database query failed"
    grep -Fxq "FIDEBOOK_GUEST_DISK_READ_OK" "$logs/alpine.txt" ||
        fail "Alpine read-only virtio disk check failed"
    grep -Fxq "FIDEBOOK_GUEST_DHCP_OK" "$logs/alpine.txt" ||
        fail "Alpine isolated virtio DHCP check failed"
    echo "FIDEBOOK_LINUX_ALPINE_PASS"
fi
[ "$host_boot_id" = "$(cat /proc/sys/kernel/random/boot_id)" ] || fail "Host boot ID changed"
printf 'FIDEBOOK_LINUX_SMOKE_PASS release=%s first=%s recovery=%s\n' "$release" "$first" "$recovery"
