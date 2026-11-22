# FideBookOS 2.0 development baseline

This is the implementation worktree for the v2.1 reuse-first spec. The 1.25
Android desktop and boot path remain the product baseline. The development
guest tests run manually on Fedora on the Acer Aspire A315-24P.

## Reuse inventory

| Category | Component | Source and build evidence |
| --- | --- | --- |
| UPSTREAM_REUSED_UNCHANGED | Android host | Base commit `6a518c8`, with local packaged kernel `6.18.21-fidebook #55`. The original image builder emitted and verified a new standalone 1.25 baseline image. |
| UPSTREAM_REUSED_UNCHANGED | Linux stable | Full source tree at the pinned `v6.18.64` revision, built with a guest-specific config and separate initramfs. |
| UPSTREAM_REUSED_UNCHANGED | LiberNT | Full official source checkout at the pinned commit and exact AMD64 feeds. The build uses the upstream AMD64 Debug configuration and standard `bootcd` target. |
| UPSTREAM_REUSED_PATCHED | Guest upstream patch queue | Empty. The LiberNT build uses upstream CMake switches to omit the optional embedded Linux GPU renderer, Mesa Gallium software ICD and Wine runtime payloads; no vendor source was modified. |
| NEW_INTEGRATION_GLUE | Development and Android probe | Source and artifact validation, independent builds, headless KVM tests, a private Linux virtio-serial control channel, and an opt-in Linux boot probe through Android's platform AVF service. |
| MISSING_OR_BLOCKED | Product integration | Android-side boot verification, persistent guest lifecycles, launcher, window transport, product networking and other brokers, suspend, signed updates and real-device release tests. |

### Domain N source to build map

Paths here are relative to the pinned official checkout. Outputs refer to the
AMD64 Debug Ninja target graph under `output-Clang-amd64-debug-docker`. A row
identifies the existing upstream component, with its test status listed
separately in the build evidence.

| Upstream component | Build output or use |
| --- | --- |
| `ntos/` including `mm/`, `ke/`, `ps/`, `cm/` | `ntos/ntoskrnl.exe` |
| `hal/halx86/` | `hal/halx86/hal.dll` |
| `boot/freeldr/`, `bootloader/`, `boot/bootdata/` | Upstream FreeLoader and boot manager for the boot image |
| `dll/ntdll/`, `dll/win32/` | NT and Win32 user-mode libraries selected by upstream |
| `base/system/smss/`, `subsystems/` | Session Manager and upstream subsystems including the Windows environment |
| `drivers/storage/port/vioblk/` | `drivers/storage/port/vioblk/vioblk.sys`, an existing VirtIO block-driver candidate |
| `drivers/network/dd/netkvm/` | `drivers/network/dd/netkvm/netkvm.sys`, an existing VirtIO NIC-driver candidate |
| `drivers/`, `sdk/`, `modules/` | All source retained. Upstream AMD64 build and boot-media selection apply. |

The first NT boot test uses a read-only virtual CD and an emulated VGA adapter.
Storage and NIC targets above remain available for later private disks and
brokered networking. There is no PCI, USB or GPU passthrough. Optional DXIL
conversion and FFmpeg payloads are absent from this baseline. Each checkout
preserves its license files. LiberNT has GPL-3.0 terms and additional GPL and
LGPL notices. Mesa has a per-file license inventory. FEX, Zydis and Zycore
include MIT notices. DirectX-Headers is MIT. Review corresponding-source and
notice requirements before distributing artifacts.

## Isolation decision

Use KVM with QEMU for initial guest bring-up. The Live USB probe calls the
existing Android Virtualization Framework raw VM interface. Device-side
validation must confirm availability and permissions on this specific build.

| Question | KVM development backend | Static partitioning |
| --- | --- | --- |
| CPU and memory | Fedora successfully created a KVM VM and vCPU. Linux tests use 1 scheduled vCPU and 256 MiB guest RAM, with at least 1,280 MiB available before starting. | Requires reserved RAM/core layout, interrupt routing and guest adaptations. No partition layout has been proven. |
| Hardware and DMA | Guests see emulated devices only. Fedora exposes an AMD IOMMU and 27 groups. The Android #55 image has `CONFIG_KVM_AMD=y` and lacks `CONFIG_AMD_IOMMU`. | Direct assignment would need a validated Android-side IOMMU, device isolation and reset behavior. |
| Boot and recovery | A development test is a disposable host process. Guests start only from an explicit command. A Linux guest panic ended the VM and the next launch booted with a fresh ID. | Needs root-cell setup and firmware/boot validation before a safe rollback can be demonstrated. |
| Graphics and power | Host continues owning display and hardware. Guest windows, Android responsiveness and suspend are separate integration tests. | Adds device and power-transition ownership questions. No measurements taken. |

Measured under Fedora on the Acer: AMD Ryzen 3 7320U (4 cores, 8 logical CPUs),
7,154 MiB visible RAM, UEFI with Secure Boot disabled, Radeon 610M
(`1002:1506`, IOMMU group 11) with a 1920×1080 eDP mode, MT7902
(`14c3:7902`, group 10), and MediaTek Bluetooth USB `13d3:3594`.
The Fedora drivers in use were `amdgpu` and `mt7921e`. The FideBookOS #55
payload instead includes `mt7902e.ko` from `6.18.21-fidebook`. Its dependencies
are `cfg80211`, `mac80211`, `hwmon` and `rfkill`. Stage 0 exposes the module
tree and selects the firmware directory before modalias coldplug. Firmware
includes `WIFI_MT7902_patch_mcu_1_1_hdr.bin` and `WIFI_RAM_CODE_MT7902_1.bin`
under `usb/firmware/mediatek/`. No changes are required to that path for this
prototype. Android boot time, Wi-Fi, audio, touchpad, suspend, GPU acceleration
and desktop appearance need fresh regression evidence from the installed OS.
Linux smoke tests demonstrate operation under Fedora on this hardware.

For background see the [KVM API](https://docs.kernel.org/virt/kvm/api.html),
[Jailhouse design](https://github.com/siemens/jailhouse),
[Android Virtualization Framework](https://source.android.com/docs/core/virtualization/architecture)
and [QEMU direct Linux boot](https://www.qemu.org/docs/master/system/linuxboot.html).

## Reproduce locally

Acquire the full worktrees using the origins and revisions in
[`sources.json`](sources.json). For each checkout configure `origin`, shallow
fetch the recorded commit and check it out detached. For Zydis and Zycore use
the nested submodules already pinned by FEX and Zydis. Validate both trees
using `python3 multikernel/source.py linux-stable` and
`python3 multikernel/source.py libernt`. Build tools consume source locally
and refuse mismatched origins, revisions or dirty source.

| Task | Command from the worktree root |
| --- | --- |
| Android image, given the existing private 1.25 payload and native image tools | `sh tools/make_fidebookos_image.sh --output dist/FideBookOS-1.25-baseline.img` |
| Linux kernel and initramfs | `multikernel/linux/build.sh` |
| Linux boot, separate ELF exit, injected panic, recovery and broker tests | `multikernel/linux/smoke.sh` |
| Optional Alpine userspace test, from a pinned local AMD64 image | `multikernel/linux/alpine.sh && multikernel/linux/smoke.sh --alpine` |
| LiberNT AMD64 Debug boot CD | `multikernel/libernt/build.sh` |
| Observe an AMD64 kernel execution marker from the hashed NT boot CD | `multikernel/libernt/smoke.sh` |

Linux uses GCC/binutils, make, Bison, Flex, bc, Perl and the upstream nolibc
headers. Run the boot test with x86-64 KVM, QEMU with seccomp and Python 3.
Optional `QEMU_SYSTEM_X86_64`, `QEMU_DATA_DIR` and `QEMU_BIOS` select a
locally unpacked QEMU. Linux outputs and SHA-256 checksums are under
`build/multikernel/linux/`. The smoke command checks the current artifact
manifest before opening KVM. These hashes detect changes in local files
relative to a trusted copy of the manifest. Release signing is a separate task.
The Alpine variant exports the pinned base userspace without network access.
It runs a dynamically linked BusyBox and exercises the installed package
database with `apk`. It checks VirtIO block and network with a disposable
read-only ext4 fixture and QEMU's restricted DHCP backend. Use `mkfs.ext4`
for this smoke variant. Release networking requires its own Android policy
and tests. [QEMU networking options](https://www.qemu.org/docs/master/system/invocation.html)

LiberNT uses RosBE LLVM 24 with its runtime sources, CMake, Ninja, Bash, Flex,
Bison, GCC for host tools, ccache, Python with Mako/YAML/packaging, and
Bubblewrap with network namespaces. Extract the approved, verified RosBE
archive under `build/multikernel/rosbe/llvm`, or set `ROSBE_DIR` to its parent.
Place the pinned DirectX-Headers source archive in
`build/multikernel/directx-headers-v1.619.1.tar.gz`. The build driver verifies
its checksum and seeds upstream CMake's download cache before taking the
build offline. The host package-manager and RosBE bootstrap scripts are not
run by this driver. `MESA_GALLIUM_FROM_SOURCE=OFF` is passed as an upstream
option: this revision's Gallium source check expects `libs/zlib/zlib.h` under
`sdk/include/libernt`, but ships it only under `sdk/include/reactos`. The
software ICD is not needed for the NT baseline, so no vendor patch is kept.
See upstream [README](https://github.com/LiberNT/LiberNT/blob/213e3ca28ab0f0c5ab74a937fff2c9e352171810/README.md)
and [INSTALL](https://github.com/LiberNT/LiberNT/blob/213e3ca28ab0f0c5ab74a937fff2c9e352171810/INSTALL.md).

### Test the Android AVF path from Live USB

```sh
multikernel/linux/build.sh
sh tools/make_fidebookos_image.sh --avf-linux-probe --output dist/FideBookOS-AVF-Linux-Probe.img
```

Boot the resulting experimental image on dedicated USB media and select
**Live**. The image contains the verified Linux kernel and a minimal
initramfs. Android init starts the probe once after `sys.boot_completed=1`.
It stages the guest files under Android's private temporary directory,
checks their hashes, and asks AVF to launch a single-vCPU, unprotected
256 MiB guest with a bounded timeout. The experiment uses no virtual disk,
network, shared directories or device passthrough. Check
`fidebook/logs/boot-N/avf-linux.txt` on the stick for `AVF_LINUX_PASS`
or the specific Android/AVF error. The AVF path uses the platform's
[headless custom VM interface](https://android.googlesource.com/platform/packages/modules/Virtualization/+/a0331566b135c45cb24345d7d2278c7c9cfe8785/docs/custom_vm.md).

The probe is scoped to the opt-in Live USB image. The ordinary desktop and
the existing installed system still use the normal boot path. Retain the
preexisting 1.25 image and checksum for recovery.

## Linux development control channel

The host creates an anonymous socket pair and passes one endpoint to QEMU.
QEMU presents it as a dedicated VirtIO serial port, separate from serial boot
logs. The peer is the VM created by that process. Each fixed-size 24-byte
message contains the 4-byte `FBOS` magic, one byte each for version, operation,
sequence and value, then a 16-byte random session identifier. Version 1
accepts HELLO (0), HEALTH (1), LAUNCH (2) and STOP (3) in order. Those
parenthesized values are sequence numbers. Operation codes are 1 through 4.
LAUNCH accepts only the sample app ID 1. Replies include the request
operation with bit 7 set and return the sample process exit code.

The host bounds startup, request wait, shutdown and log size. A repeated or
out-of-sequence launch terminates the test guest and cannot start a second
copy of the sample. The socket bounds peer access to the spawned VM; the
session identifier keeps requests tied to one run. This prototype offers
no general-purpose commands, resource grants, shared memory or filesystem
access. Android integration still needs a guest-ready state machine,
per-app authorization, revocation and reconnect behavior.

## Evidence on 2026-11-22

- Android image `dist/FideBookOS-1.25-baseline.img` verified against SHA-256
  `417b34ad50a7406e110246fb2719d80545ce79b5e7e863ef8d4ffa9c72792096`.
  Release checks passed 17/17, GPU selection 36/36, boot policy 31/31,
  hardware detection 15/15, and image policy 27/27.
- Linux guest kernel and initramfs hashes are in
  `build/multikernel/linux/SHA256SUMS`. The selected test log directory is
  `build/multikernel/linux/smoke.fMLp9EEA/`. It records boot IDs
  `ec0a4787-70fe-4933-9c94-149d7909375f` and
  `a8c9e6a4-e59e-4b46-adb3-ca4c930b4113` before and after the fault.
  Broker launch, replay rejection, foreign-session rejection and dynamic ELF execution passed.
- See [status.json](status.json) for the machine-readable acceptance status.
