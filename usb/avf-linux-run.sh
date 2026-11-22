#!/system/bin/sh
# One-shot Linux guest boot probe on Android through the platform AVF service.
set -eu
PATH=/system/bin
export PATH
umask 077

case "${1:-}" in ''|*[!0-9]*) exit 2;; esac
payload=/postinstall/fidebook/avf-linux
log=/postinstall/fidebook/logs/boot-$1/avf-linux.txt
vm=/apex/com.android.virt/bin/vm

exec > "$log" 2>&1
fail() { echo "AVF_LINUX_FAILED $*"; exit 1; }

[ "$(getprop sys.boot_completed)" = 1 ] || fail "Android boot is incomplete"
[ -x "$vm" ] || fail "AVF vm tool missing from the activated APEX"
[ -c /dev/kvm ] || fail "KVM device unavailable"
awk '$1 == "MemAvailable:" && $2 >= 1310720 {ok = 1} END {exit !ok}' /proc/meminfo ||
    fail "Need 1280 MiB available for the 256 MiB VM"
work=$(mktemp -d /data/local/tmp/fidebook-avf.XXXXXXXX) || fail "cannot allocate private staging"
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

cd "$work"
for asset in kernel initramfs.cpio; do
    cp "$payload/$asset" "$asset" || fail "copying $asset"
done
# Check the copied files in private storage and accept only the two known names.
awk '
    NF != 2 || length($1) != 64 || $1 ~ /[^0-9a-f]/ {bad = 1}
    $2 == "kernel" {kernel++}
    $2 == "initramfs.cpio" {initrd++}
    {print}
    END {exit (bad || NR != 2 || kernel != 1 || initrd != 1)}
' "$payload/SHA256SUMS" > SHA256SUMS || fail "invalid guest manifest"
sha256sum -c SHA256SUMS || fail "guest checksum mismatch"

cat > vm.json <<JSON
{
    "kernel": "$work/kernel",
    "initrd": "$work/initramfs.cpio",
    "params": "console=hvc0 rdinit=/init panic=1",
    "console_input_device": "hvc0",
    "protected": false,
    "memory_mib": 256,
    "platform_version": "~1.0"
}
JSON

echo "AVF_LINUX_STARTING"
status=0
(ulimit -f 2048; timeout -k 3 35 "$vm" run --console "$work/console.log" "$work/vm.json") \
    </dev/null > cli.log 2>&1 || status=$?
echo "AVF_LINUX_VM_EXIT status=$status"
tail -c 16384 cli.log
[ -f console.log ] || fail "AVF did not write a guest console log"
tail -c 65536 console.log | tr -d '\r' > guest-tail.txt
cat guest-tail.txt
grep -Eq '^FIDEBOOK_GUEST_READY pid=1 release=[^[:space:]]+-fidebook-guest boot_id=[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' guest-tail.txt &&
    grep -Fxq 'FIDEBOOK_GUEST_EXIT code=42' guest-tail.txt ||
    fail "guest PID 1 and sample exit were not confirmed"
echo "AVF_LINUX_PASS"
