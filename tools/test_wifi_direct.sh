#!/bin/sh
# Shell unit test of the Wi-Fi Direct feature override in usb/hook.sh (fake /sys and
# fake /new trees, no root, no mounts). Pulls the marked block out of hook.sh so what
# is tested is what boots.
#   sh tools/test_wifi_direct.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
HOOK=$HERE/../usb/hook.sh
T=$(mktemp -d "${TMPDIR:-/tmp}/wifidirect.XXXXXX"); trap 'rm -rf "$T"' EXIT
sed -n '/^# --- Wi-Fi Direct feature/,/^# --- end Wi-Fi Direct feature ---/p' "$HOOK" > "$T/block.sh"
[ -s "$T/block.sh" ] || { echo "FAIL: marker block not found in hook.sh"; exit 1; }
log() { echo "$*" >> "$T/log"; }
mount() { echo "$*" >> "$T/mounts"; return ${MOUNT_RC:-0}; }
. "$T/block.sh"
fails=0; n=0

mk() { # mk "vendor:device ..." has_xml
  rm -rf "$T/sys" "$T/new" "$T/tmp" "$T/log" "$T/mounts"
  mkdir -p "$T/sys/bus/pci/devices" "$T/new/vendor/etc/permissions" "$T/tmp"
  i=0
  for vd in $1; do
    i=$((i+1)); d="$T/sys/bus/pci/devices/0000:0$i:00.0"; mkdir -p "$d"
    echo "${vd%%:*}" > "$d/vendor"; echo "${vd#*:}" > "$d/device"
  done
  [ "$2" = 1 ] && echo '<permissions><feature name="android.hardware.wifi.direct" /></permissions>' \
    > "$T/new/vendor/etc/permissions/android.hardware.wifi.direct.xml"
  :
}
check() { # name pci has_xml WIFI_DIRECT expect(hidden|kept)
  n=$((n+1)); mk "$2" "$3"
  SYSFS=$T/sys NEWROOT=$T/new FIDEBOOK_TMP=$T/tmp WIFI_DIRECT=$4
  export SYSFS NEWROOT FIDEBOOK_TMP WIFI_DIRECT
  fidebook_wifi_direct; rc=$?
  got=kept
  grep -q "android.hardware.wifi.direct.xml" "$T/mounts" 2>/dev/null && got=hidden
  if [ "$got" = "$5" ] && [ "$rc" = 0 ]; then
    echo "ok   $1 -> $got"
  else
    echo "FAIL $1: wanted $5, got $got (rc=$rc)"; cat "$T/log" "$T/mounts" 2>/dev/null; fails=$((fails+1))
  fi
  if [ "$got" = hidden ]; then
    grep -q '<permissions/>' "$T/tmp/no_wifi_direct.xml" || { echo "FAIL $1: stub is not an empty <permissions/>"; fails=$((fails+1)); }
    grep -q 'feature' "$T/tmp/no_wifi_direct.xml" && { echo "FAIL $1: stub still declares a feature"; fails=$((fails+1)); }
  fi
}
MT7902=0x14c3:0x7902; MT7922=0x14c3:0x0616; INTEL_AX=0x8086:0x2725; AMD_GPU=0x1002:0x1506
check "MT7902 (Acer A315-24P), auto"      "$AMD_GPU $MT7902" 1 auto hidden
check "MT7902, WIFI_DIRECT=1 keeps it"    "$MT7902"          1 1    kept
check "Intel AX210, auto keeps it"        "$INTEL_AX"        1 auto kept
check "MT7922 (has CNM), auto keeps it"   "$MT7922"          1 auto kept
check "Intel, WIFI_DIRECT=0 hides it"     "$INTEL_AX"        1 0    hidden
check "unset WIFI_DIRECT acts as auto"    "$MT7902"          1 ""   hidden
check "no vendor xml: nothing to do"      "$MT7902"          0 auto kept
check "no PCI Wi-Fi at all"               ""                 1 auto kept
n=$((n+1)); mk "$MT7902" 1; MOUNT_RC=1 SYSFS=$T/sys NEWROOT=$T/new FIDEBOOK_TMP=$T/tmp WIFI_DIRECT=auto
export SYSFS NEWROOT FIDEBOOK_TMP WIFI_DIRECT MOUNT_RC
if fidebook_wifi_direct; then echo "FAIL bind failure must return non-zero"; fails=$((fails+1)); else echo "ok   bind failure reported (hook logs it, boot continues)"; fi
unset MOUNT_RC
if [ $fails = 0 ]; then echo "WIFI_DIRECT_TEST_PASS ($n checks)"; else echo "WIFI_DIRECT_TEST_FAIL ($fails of $n)"; exit 1; fi
