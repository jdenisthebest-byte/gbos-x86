#!/bin/sh
# tools/install_dualboot.sh: Non-Destructive Persistent Dual-Boot Installer for FideBookOS 1.0 Stable
# Installs FideBookOS on a target disk alongside existing Windows / Linux installations.
# Usage: sudo tools/install_dualboot.sh --target /dev/sdX [options]
set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
U=$ROOT/usb
TARGET_DISK=""
EFI_PART=""
SYS_SIZE="10G"
META_SIZE="64M"
DATA_SIZE="64G"
REFORMAT=0
DRY_RUN=0
AUTO_TAILOR=0
ALLOW_INTERNAL=0
ALLOW_ROOT=0

say() { printf '\n== %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage: sudo $0 --target <disk> [options]

Options:
  --target <disk>        Target disk device (e.g. /dev/sda, /dev/sdb). REQUIRED.
  --efi-part <part>      EFI partition to use (default: auto-detected).
  --sys-size <size>      Size of FIDESYS partition (default: 10G).
  --meta-size <size>     Size of FIDE_META partition (default: 64M).
  --data-size <size>     Size of FIDE_DATA partition (default: 64G).
  --reformat             Re-format existing FideBookOS partitions.
  --allow-internal       Allow targeting internal NVMe drives (/dev/nvme*).
  --allow-root           Allow targeting the disk holding the active root filesystem.
  --dry-run              Simulate operations without writing changes.
  -h, --help             Show this help message.
EOF
  exit "${1:-1}"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --target) TARGET_DISK="$2"; shift 2;;
    --efi-part) EFI_PART="$2"; shift 2;;
    --sys-size) SYS_SIZE="$2"; shift 2;;
    --meta-size) META_SIZE="$2"; shift 2;;
    --data-size) DATA_SIZE="$2"; shift 2;;
    --reformat) REFORMAT=1; shift;;
    --allow-internal) ALLOW_INTERNAL=1; shift;;
    --allow-root) ALLOW_ROOT=1; shift;;
    --dry-run) DRY_RUN=1; shift;;
    -a|--auto|--host) AUTO_TAILOR=1; shift;;
    -h|--help) usage 0;;
    *) die "Unknown argument: $1";;
  esac
done

for _v in SYS_SIZE META_SIZE DATA_SIZE; do
  eval "_x=\$$_v"
  case "$_x" in *[!0-9]*) ;; *) eval "$_v=${_x}G";; esac
done
[ -n "$TARGET_DISK" ] || usage 1
[ -b "$TARGET_DISK" ] || die "$TARGET_DISK is not a valid block device."
[ "$(id -u)" -eq 0 ] || die "This script requires root privileges. Please run with sudo."

ROOT_DEV=$(findmnt -n -o SOURCE / 2>/dev/null || true)
if [ -n "$ROOT_DEV" ] && echo "$ROOT_DEV" | grep -q "${TARGET_DISK##*/}"; then
  [ $ALLOW_ROOT -eq 1 ] || die "$TARGET_DISK holds your active host root filesystem ($ROOT_DEV). Pass --allow-root if intentional."
fi

_d=${TARGET_DISK##*/}
if [ "$(cat /sys/block/$_d/removable 2>/dev/null)" != 1 ] && ! readlink -f "/sys/block/$_d" 2>/dev/null | grep -q '/usb[0-9]'; then
  [ $ALLOW_INTERNAL -eq 1 ] || die "$TARGET_DISK is an internal disk. Pass --allow-internal to confirm."
fi

say "Target disk: $TARGET_DISK"

if [ -z "$EFI_PART" ]; then
  for p in $(lsblk -rn -o NAME,PARTTYPE "$TARGET_DISK" 2>/dev/null | awk '$2 ~ /c12a7328-f81f-11d2-ba4b-00a0c93ec93b/i {print $1}'); do
    EFI_PART="/dev/$p"
    break
  done
  if [ -z "$EFI_PART" ]; then
    for p in $(lsblk -rn -o NAME,LABEL "$TARGET_DISK" 2>/dev/null | awk '$2 ~ /^(EFI|SYSTEM|ESP|FIDE_EFI)$/i {print $1}'); do
      EFI_PART="/dev/$p"
      break
    done
  fi
fi

[ -n "$EFI_PART" ] && [ -b "$EFI_PART" ] || die "Could not identify EFI partition on $TARGET_DISK. Specify with --efi-part."
say "EFI partition: $EFI_PART"

SYS_PART=$(lsblk -rn -o NAME,LABEL "$TARGET_DISK" 2>/dev/null | awk '$2=="FIDESYS"{print "/dev/"$1; exit}')
META_PART=$(lsblk -rn -o NAME,LABEL "$TARGET_DISK" 2>/dev/null | awk '$2=="FIDE_META"{print "/dev/"$1; exit}')
DATA_PART=$(lsblk -rn -o NAME,LABEL "$TARGET_DISK" 2>/dev/null | awk '$2=="FIDE_DATA"{print "/dev/"$1; exit}')

if [ -n "$SYS_PART" ] && [ -n "$META_PART" ] && [ -n "$DATA_PART" ]; then
  say "Found existing FideBookOS partitions on $TARGET_DISK:"
  echo "  FIDESYS:   $SYS_PART"
  echo "  FIDE_META: $META_PART"
  echo "  FIDE_DATA: $DATA_PART"
  ALREADY_PARTITIONED=1
else
  ALREADY_PARTITIONED=0
fi

if [ $DRY_RUN -eq 1 ]; then
  say "[DRY RUN] Target: $TARGET_DISK (partitions present: $(lsblk -no NAME "$TARGET_DISK" 2>/dev/null | tr '\n' ' '))"
  say "[DRY RUN] Would allocate $SYS_SIZE for FIDESYS, $META_SIZE for FIDE_META, and $DATA_SIZE for FIDE_DATA into free space."
  exit 0
fi

if [ $ALREADY_PARTITIONED -eq 0 ]; then
  command -v sgdisk >/dev/null 2>&1 || die "sgdisk is required to partition $TARGET_DISK non-destructively."
  say "Disk $TARGET_DISK:"
  lsblk -o NAME,SIZE,FSTYPE,LABEL,PARTTYPENAME "$TARGET_DISK" 2>/dev/null
  DSERIAL=$(lsblk -dno SERIAL "$TARGET_DISK" 2>/dev/null | tr -d ' ')
  [ -n "$DSERIAL" ] || DSERIAL=$(basename "$TARGET_DISK")
  echo "This adds FIDESYS ($SYS_SIZE), FIDE_META ($META_SIZE) and FIDE_DATA ($DATA_SIZE) in unallocated space, puts the kernel in $EFI_PART"
  echo "as EFI/fidebookos/BOOTX64.EFI and, when GRUB is present, adds a menu entry to /etc/grub.d/40_custom. No existing partition is modified."
  printf 'To continue type the serial number (%s) exactly: ' "$DSERIAL"
  read -r _a
  [ "$_a" = "$DSERIAL" ] || die "Cancelled. Nothing was written to $TARGET_DISK."

  say "Creating FideBookOS partitions non-destructively into unallocated free space..."
  sgdisk \
    -n 0:0:+"$SYS_SIZE"  -t 0:0700 -c 0:"FIDESYS" \
    -n 0:0:+"$META_SIZE" -t 0:8300 -c 0:"FIDE_META" \
    -n 0:0:+"$DATA_SIZE" -t 0:8300 -c 0:"FIDE_DATA" \
    "$TARGET_DISK" || die "sgdisk failed to create partitions. Check free space on $TARGET_DISK."
  partprobe "$TARGET_DISK" 2>/dev/null || sleep 2

  SYS_PART=$(lsblk -rn -o NAME,LABEL "$TARGET_DISK" 2>/dev/null | awk '$2=="FIDESYS"{print "/dev/"$1; exit}')
  META_PART=$(lsblk -rn -o NAME,LABEL "$TARGET_DISK" 2>/dev/null | awk '$2=="FIDE_META"{print "/dev/"$1; exit}')
  DATA_PART=$(lsblk -rn -o NAME,LABEL "$TARGET_DISK" 2>/dev/null | awk '$2=="FIDE_DATA"{print "/dev/"$1; exit}')
  [ -n "$SYS_PART" ] && [ -n "$META_PART" ] && [ -n "$DATA_PART" ] || die "Could not resolve newly created partitions on $TARGET_DISK"
fi

if [ $ALREADY_PARTITIONED -eq 0 ] || [ $REFORMAT -eq 1 ]; then
  say "Formatting partitions ($SYS_PART, $META_PART, $DATA_PART)..."
  mkfs.vfat -F 32 -n FIDESYS "$SYS_PART"
  mkfs.ext4 -F -L FIDE_META "$META_PART"
  mkfs.ext4 -F -O verity -L FIDE_DATA "$DATA_PART"
fi

MNT_SYS=$(mktemp -d)
trap 'umount "$MNT_SYS" 2>/dev/null; rmdir "$MNT_SYS" 2>/dev/null' EXIT INT TERM
mount "$SYS_PART" "$MNT_SYS"

if [ -z "$META_PART" ] && [ ! -f "$MNT_SYS/fidebook/metadata.img" ]; then
  say "Creating loopback metadata.img (64 MB ext4) inside FIDESYS..."
  mkdir -p "$MNT_SYS/fidebook"
  dd if=/dev/zero of="$MNT_SYS/fidebook/metadata.img" bs=1M count=64 status=none
  mkfs.ext4 -F -q -L FIDE_META "$MNT_SYS/fidebook/metadata.img"
fi

say "Copying FideBookOS system files to $SYS_PART (FIDESYS)..."
mkdir -p "$MNT_SYS/EFI/BOOT" "$MNT_SYS/fidebook/logs"
[ -f "$U/out/BOOTX64.EFI" ] && cp "$U/out/BOOTX64.EFI" "$MNT_SYS/EFI/BOOT/BOOTX64.EFI"
[ -f "$ROOT/kernel/out/busybox" ] && cp "$ROOT/kernel/out/busybox" "$MNT_SYS/busybox"
[ -x "$U/installer/bin/fidebook-gui" ] && cp "$U/installer/bin/fidebook-gui" "$MNT_SYS/fidebook-gui"

for f in hook.sh oobe_apply.sh optimize.sh aidiag.sh native_zygote.sh early_patch.sh hwdetect.sh install.sh apex_patch.sh fidebook.cfg \
         crossystem bootdisk.img libkm_compat.so system_ext_manifest.xml soft_gk; do
  [ -f "$U/$f" ] && cp "$U/$f" "$MNT_SYS/fidebook/$f"
done

for d in branding firmware patched audio installer kmod modules surface ksu; do
  [ -d "$U/$d" ] && { mkdir -p "$MNT_SYS/fidebook/$d"; cp -R "$U/$d/." "$MNT_SYS/fidebook/$d/"; }
done

SUPER=""
for s in "$ROOT/dist" "$ROOT/build"; do [ -f "$s/super.img" ] && [ -f "$s/super.layout" ] && { SUPER=$s; break; }; done
if [ -z "$SUPER" ]; then
  P=$ROOT/lapis/parts
  for n in system_a vendor_a product_a system_ext_a system_dlkm_a vendor_dlkm_a; do [ -f "$P/$n.img" ] || die "missing $P/$n.img"; done
  mkdir -p "$ROOT/build"
  say "Building super.img from lapis/parts ..."
  python3 "$U/make_super.py" "$ROOT/build/super.img" "$ROOT/build/super.layout" \
    system_a="$P/system_a.img" vendor_a="$P/vendor_a.img" product_a="$P/product_a.img" \
    system_ext_a="$P/system_ext_a.img" system_dlkm_a="$P/system_dlkm_a.img" vendor_dlkm_a="$P/vendor_dlkm_a.img" || die "make_super.py failed"
  SUPER=$ROOT/build
fi
say "Copying $SUPER/super.img ..."
cp "$SUPER/super.img" "$MNT_SYS/fidebook/super.img" && cp "$SUPER/super.layout" "$MNT_SYS/fidebook/super.layout" || die "copying super.img failed"

sed -i 's/^MODE=.*/MODE=boot/' "$MNT_SYS/fidebook/fidebook.cfg" 2>/dev/null || true

if [ "$AUTO_TAILOR" = 1 ] && [ -f "$ROOT/tools/detect_hardware.sh" ]; then
  . "$ROOT/tools/detect_hardware.sh"
  detect_host_hardware
  say "Tailoring fidebook.cfg for host hardware: $DETECTED_DEVICE_MODEL ..."
  apply_hardware_config "$MNT_SYS/fidebook/fidebook.cfg"
fi

MNT_EFI=$(mktemp -d)
mount "$EFI_PART" "$MNT_EFI"
mkdir -p "$MNT_EFI/EFI/fidebookos"
if [ -f "$U/out/BOOTX64.EFI" ]; then
  cp "$U/out/BOOTX64.EFI" "$MNT_EFI/EFI/fidebookos/BOOTX64.EFI"
  say "Installed FideBookOS UEFI kernel to $EFI_PART -> EFI/fidebookos/BOOTX64.EFI"
fi
umount "$MNT_EFI" && rmdir "$MNT_EFI"

if command -v efibootmgr >/dev/null 2>&1 && [ -d /sys/firmware/efi/efivars ]; then
  EFI_NUM=$(echo "$EFI_PART" | grep -o '[0-9]*$')
  EFI_DISK=$(echo "$EFI_PART" | sed -E 's/p?[0-9]+$//')
  if ! efibootmgr 2>/dev/null | grep -q "FideBookOS"; then
    say "Registering 'FideBookOS' in motherboard UEFI NVRAM..."
    efibootmgr -c -d "$EFI_DISK" -p "$EFI_NUM" -L "FideBookOS" -l '\EFI\fidebookos\BOOTX64.EFI' >/dev/null 2>&1 || true
  fi
fi

if [ -d /etc/grub.d ] && command -v update-grub >/dev/null 2>&1; then
  SYS_UUID=$(blkid -s UUID -o value "$SYS_PART" 2>/dev/null || true)
  if [ -n "$SYS_UUID" ] && ! grep -q "FideBookOS" /etc/grub.d/40_custom 2>/dev/null; then
    say "Adding FideBookOS dual-boot menu entry to /etc/grub.d/40_custom..."
    cat <<GRUB_EOF >> /etc/grub.d/40_custom

menuentry "FideBookOS 1.0 Stable" --class android --class gnu-linux --class os {
    insmod part_gpt
    insmod fat
    search --no-floppy --fs-uuid --set=root $SYS_UUID
    chainloader /EFI/BOOT/BOOTX64.EFI
}
GRUB_EOF
    update-grub || true
  fi
fi

sync
say "FideBookOS 1.0 Stable persistent dual-boot installation complete!"
echo "Reboot and select FideBookOS from GRUB or your UEFI boot menu (F12)."
