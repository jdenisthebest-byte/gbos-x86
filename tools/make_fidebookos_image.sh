#!/bin/sh
# make_fidebookos_image.sh: build a flashable FideBookOS 1.25 USB or persistent image (100% offline).
#
# Supported modes:
#   standard: ~6.4 GiB GPT image (live USB + graphical installer, MODE=ask)
#     p1 EFI        256 MiB FAT32  EFI/BOOT/BOOTX64.EFI
#     p2 FIDEBOOK     6 GiB FAT32  /fidebook: super.img, graphical installer, branding, patches, modules
#
#   looper: persistent GPT image matching install.sh layout (MODE=boot)
#     p1 FIDE_EFI   512 MiB FAT32  EFI/BOOT/BOOTX64.EFI
#     p2 FIDESYS      8 GiB FAT32  /fidebook: super.img, branding, patches, MODE=boot
#     p3 FIDE_META   64 MiB ext4   Android /metadata
#     p4 FIDE_DATA    N GiB ext4   Android /data (sparse, expands up to N GiB)
#
# Usage:
#   sh tools/make_fidebookos_image.sh [--type standard|looper] [--data-size N_GB] [--name NAME] [--output FILE] [--auto] [OUT_DIR]
set -e
export PATH="/usr/sbin:/sbin:$PATH"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="$ROOT/dist"
BUILD_TYPE="standard"
DATA_GB=64
AUTO_TAILOR=0
CUSTOM_NAME=""

while [ $# -gt 0 ]; do
  case "$1" in
    --type=*) BUILD_TYPE="${1#*=}";;
    --type) shift; BUILD_TYPE="$1";;
    --data-size=*) DATA_GB="${1#*=}";;
    --data-size) shift; DATA_GB="$1";;
    --name=*) CUSTOM_NAME="${1#*=}"; CUSTOM_NAME="${CUSTOM_NAME%.img}";;
    --name) shift; CUSTOM_NAME="${1%.img}";;
    --output=*|-o=*) _op="${1#*=}"; OUT="$(dirname "$_op")"; CUSTOM_NAME="$(basename "$_op" .img)";;
    --output|-o) shift; OUT="$(dirname "$1")"; CUSTOM_NAME="$(basename "$1" .img)";;
    -a|--auto|--host) AUTO_TAILOR=1;;
    standard|looper|loopback)
      case "$1" in loopback) BUILD_TYPE="looper";; *) BUILD_TYPE="$1";; esac
      ;;
    *)
      if [ -d "$1" ] || [ ! -e "$1" ]; then
        case "$1" in *.img) OUT="$(dirname "$1")"; CUSTOM_NAME="$(basename "$1" .img)";; *) OUT="$1";; esac
      fi
      ;;
  esac
  shift
done

case "$BUILD_TYPE" in
  looper|loopback) BUILD_TYPE="looper";;
  *) BUILD_TYPE="standard";;
esac

for _req in mkfs.fat mcopy mdir sfdisk truncate dd; do
  command -v "$_req" >/dev/null 2>&1 || { echo "missing required host tool: $_req" >&2; exit 1; }
done
[ "$BUILD_TYPE" != "looper" ] || command -v mke2fs >/dev/null 2>&1 || { echo "missing required host tool: mke2fs" >&2; exit 1; }

U=$ROOT/usb
P=$ROOT/lapis/parts
if [ -n "$CUSTOM_NAME" ]; then
  NAME="$CUSTOM_NAME"
elif [ "$BUILD_TYPE" = "looper" ]; then
  NAME="FideBookOS-1.25-looper-$(date +%Y%m%d)"
else
  NAME="FideBookOS-1.25"
fi
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
STAGE="$OUT/$NAME.stage"
mkdir -p "$OUT"; rm -rf "$STAGE"; mkdir -p "$STAGE/efi/EFI/BOOT" "$STAGE/fidebook/fidebook" "$STAGE/fidebook/EFI/BOOT"

# 1. System: super.img from Google's partitions or pre-built build/super.img
if [ -f "$ROOT/build/super.img" ] && [ -f "$ROOT/build/super.layout" ]; then
  echo "== super.img (reusing pre-built image from build/)"
  cp "$ROOT/build/super.img" "$STAGE/fidebook/fidebook/super.img"
  cp "$ROOT/build/super.layout" "$STAGE/fidebook/fidebook/super.layout"
elif [ -f "$ROOT/dist/super.img" ] && [ -f "$ROOT/dist/super.layout" ]; then
  echo "== super.img (reusing pre-built image from dist/)"
  cp "$ROOT/dist/super.img" "$STAGE/fidebook/fidebook/super.img"
  cp "$ROOT/dist/super.layout" "$STAGE/fidebook/fidebook/super.layout"
else
  for n in system_a vendor_a product_a system_ext_a system_dlkm_a vendor_dlkm_a; do
    [ -f "$P/$n.img" ] || { echo "missing $P/$n.img"; exit 1; }
  done
  echo "== super.img"
  python3 "$U/make_super.py" "$STAGE/fidebook/fidebook/super.img" "$STAGE/fidebook/fidebook/super.layout" \
    system_a="$P/system_a.img" vendor_a="$P/vendor_a.img" product_a="$P/product_a.img" \
    system_ext_a="$P/system_ext_a.img" system_dlkm_a="$P/system_dlkm_a.img" vendor_dlkm_a="$P/vendor_dlkm_a.img"
fi

# 2. Everything else stage0/hook/install expect on FIDEBOOK
echo "== assembling FideBookOS files ($BUILD_TYPE mode)"
cp "$U/out/BOOTX64.EFI" "$STAGE/efi/EFI/BOOT/BOOTX64.EFI"
cp "$U/out/BOOTX64.EFI" "$STAGE/fidebook/EFI/BOOT/BOOTX64.EFI"
G="$STAGE/fidebook/fidebook"
for f in hook.sh oobe_apply.sh aidiag.sh native_zygote.sh optimize.sh early_patch.sh hwdetect.sh install.sh apex_patch.sh fidebook.cfg crossystem bootdisk.img libkm_compat.so system_ext_manifest.xml soft_gk Add-FideBookOS-to-Windows-BootMenu.bat; do
  [ -f "$U/$f" ] && cp "$U/$f" "$G/$f"
done
[ -f "$U/Add-FideBookOS-to-Windows-BootMenu.bat" ] && cp "$U/Add-FideBookOS-to-Windows-BootMenu.bat" "$STAGE/fidebook/Add-FideBookOS-to-Windows-BootMenu.bat"
for d in branding firmware patched audio installer kmod modules surface ksu; do
  [ -d "$U/$d" ] && cp -R "$U/$d" "$G/$d"
done
[ -d "$U/a11y/bin" ] && cp -RL "$U/a11y" "$G/a11y"
mkdir -p "$G/logs"

if [ "$BUILD_TYPE" = "looper" ]; then
  sed -i.bak -e 's/^MODE=.*/MODE=boot/' "$G/fidebook.cfg" && rm -f "$G/fidebook.cfg.bak"
  grep -q '^MODE=boot$' "$G/fidebook.cfg" || { echo "failed to set MODE=boot in $G/fidebook.cfg"; exit 1; }
else
  if ! grep -q '^MODE=\(ask\|install\)$' "$G/fidebook.cfg"; then
    sed -i.bak -e 's/^MODE=.*/MODE=ask/' "$G/fidebook.cfg" && rm -f "$G/fidebook.cfg.bak"
  fi
fi

if [ "$AUTO_TAILOR" = 1 ]; then
  if [ -f "$ROOT/tools/detect_hardware.sh" ]; then
    . "$ROOT/tools/detect_hardware.sh"
    detect_host_hardware
    echo "== tailoring image configuration for host hardware: $DETECTED_DEVICE_MODEL"
    apply_hardware_config "$G/fidebook.cfg"
  fi
fi

cp "$ROOT/kernel/out/busybox" "$STAGE/fidebook/busybox"
[ -x "$U/installer/bin/fidebook-gui" ] && cp "$U/installer/bin/fidebook-gui" "$STAGE/fidebook/fidebook-gui"

if [ "$BUILD_TYPE" = "looper" ]; then
  cat > "$STAGE/fidebook/README.txt" <<EOF
FideBookOS 1.25: Persistent desktop image (looper mode).
Pre-configured with persistent ext4 /metadata and /data (${DATA_GB} GB sparse userdata partition).
Boots directly into FideBookOS (MODE=boot).
Settings: fidebook/fidebook.cfg. Logs: fidebook/logs/boot-N/.
EOF
else
  cat > "$STAGE/fidebook/README.txt" <<'EOF'
FideBookOS 1.25: Desktop Android OS for x86_64 laptops (AMD Ryzen Radeon & Intel 6th Gen+).
Boot this USB from your UEFI Boot Menu (F12 / Esc / F2) to launch the FideBookOS Graphical Menu:
  1) Try FideBookOS Live (runs from USB, touches nothing on your SSD)
  2) Install or Update FideBookOS on Internal SSD (graphical installer: Dual-Boot or Erase Disk)
  3) Boot Installed FideBookOS from Internal SSD
Settings: fidebook/fidebook.cfg (MODE, DEVICE_MODEL, LIQUID_GLASS, MOTION_BLUR, DENSITY, RESOLUTION ...).
EOF
fi
du -sh "$STAGE/fidebook/fidebook/super.img" "$STAGE/fidebook"

# 3. Assemble the GPT image offline using native host tools
echo "== assembling GPT image ($NAME.img)"
IMG="$OUT/$NAME.img"
WORKP="$OUT/$NAME.parts"
rm -rf "$WORKP"; mkdir -p "$WORKP"

if [ "$BUILD_TYPE" = "looper" ]; then
  EFI_MB=512; SYS_MB=8192; META_MB=64; DATA_MB=$(( DATA_GB * 1024 ))
  truncate -s ${EFI_MB}M "$WORKP/p1.fat"
  mkfs.fat -F 32 -n FIDE_EFI "$WORKP/p1.fat" >/dev/null
  mcopy -s -i "$WORKP/p1.fat" "$STAGE/efi/EFI" ::/

  truncate -s ${SYS_MB}M "$WORKP/p2.fat"
  mkfs.fat -F 32 -n FIDESYS "$WORKP/p2.fat" >/dev/null
  mcopy -s -i "$WORKP/p2.fat" "$STAGE/fidebook/"* ::/

  truncate -s ${META_MB}M "$WORKP/p3.ext4"
  mke2fs -F -q -t ext4 -E nodiscard -L FIDE_META "$WORKP/p3.ext4"

  truncate -s ${DATA_MB}M "$WORKP/p4.ext4"
  mke2fs -F -q -t ext4 -E nodiscard -m 0 -O verity -L FIDE_DATA "$WORKP/p4.ext4"

  TOTAL_MB=$(( 1 + EFI_MB + SYS_MB + META_MB + DATA_MB + 1 ))
  rm -f "$IMG"
  truncate -s ${TOTAL_MB}M "$IMG"

  P1_SEC=$(( EFI_MB * 2048 ))
  P2_SEC=$(( SYS_MB * 2048 ))
  P3_SEC=$(( META_MB * 2048 ))
  P4_SEC=$(( DATA_MB * 2048 ))

  printf "label: gpt\nstart=2048, size=$P1_SEC, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name=\"FIDE_EFI\"\nsize=$P2_SEC, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name=\"FIDESYS\"\nsize=$P3_SEC, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name=\"FIDE_META\"\nsize=$P4_SEC, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name=\"FIDE_DATA\"\n" | sfdisk -q "$IMG"

  SEEK1=1
  SEEK2=$(( SEEK1 + EFI_MB ))
  SEEK3=$(( SEEK2 + SYS_MB ))
  SEEK4=$(( SEEK3 + META_MB ))

  dd if="$WORKP/p1.fat"  of="$IMG" bs=1M seek=$SEEK1 conv=notrunc,sparse status=none
  dd if="$WORKP/p2.fat"  of="$IMG" bs=1M seek=$SEEK2 conv=notrunc,sparse status=none
  dd if="$WORKP/p3.ext4" of="$IMG" bs=1M seek=$SEEK3 conv=notrunc,sparse status=none
  dd if="$WORKP/p4.ext4" of="$IMG" bs=1M seek=$SEEK4 conv=notrunc,sparse status=none

  rm -rf "$WORKP"
  sfdisk -l "$IMG" | tail -6
  mdir -i "$IMG@@$(( 1048576 * SEEK2 ))" ::/fidebook | head -30
else
  EFI_MB=256; SYS_MB=6400
  truncate -s ${EFI_MB}M "$WORKP/p1.fat"
  mkfs.fat -F 32 -n EFI "$WORKP/p1.fat" >/dev/null
  mcopy -s -i "$WORKP/p1.fat" "$STAGE/efi/EFI" ::/

  truncate -s ${SYS_MB}M "$WORKP/p2.fat"
  mkfs.fat -F 32 -n FIDEBOOK "$WORKP/p2.fat" >/dev/null
  mcopy -s -i "$WORKP/p2.fat" "$STAGE/fidebook/"* ::/
  rm -rf "$STAGE"

  rm -f "$IMG"
  truncate -s $(( (EFI_MB + SYS_MB + 2) * 1048576 )) "$IMG"
  printf "label: gpt\nstart=2048, size=$((EFI_MB*2048)), type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name=\"FideBookOS EFI\"\nsize=$((SYS_MB*2048)), type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name=\"FideBookOS\"\n" | sfdisk -q "$IMG"

  dd if="$WORKP/p1.fat" of="$IMG" bs=1M seek=1 conv=notrunc,sparse status=none
  dd if="$WORKP/p2.fat" of="$IMG" bs=1M seek=$((1 + EFI_MB)) conv=notrunc,sparse status=none

  rm -rf "$WORKP"
  sfdisk -l "$IMG" | tail -4
  mdir -i "$IMG@@$((1048576 * (1 + EFI_MB)))" ::/fidebook | head -30
fi

rm -rf "$STAGE"
(cd "$OUT" && { sha256sum "$NAME.img" 2>/dev/null || shasum -a 256 "$NAME.img"; } > "$NAME.img.sha256" && cat "$NAME.img.sha256")
echo "Logical size:  $(ls -lh "$IMG" | awk '{print $5}')"
echo "Physical size: $(du -sh "$IMG" | awk '{print $1}') (sparse image)"
ls -la "$IMG"
echo "Write $IMG to target USB drive with balenaEtcher, Rufus, or: sudo dd if=$IMG of=/dev/sdX bs=4M status=progress oflag=sync"
