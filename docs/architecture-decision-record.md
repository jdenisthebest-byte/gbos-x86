# Architecture decision record: isolation backend for the three kernels

**Date:** 2026-11-22
**Status:** Accepted for the development baseline; device-side validation still required
**Spec context:** FideBookOS v2.1 master specification, sections 2, 5, 24, 25 and 41

## Context

FideBookOS 2.0 must run three independently privileged kernels while keeping
one unchanged Android desktop: Domain A (the existing Android/Linux host and
trusted UI), Domain L (a separately booted desktop Linux kernel) and Domain N
(a separately booted, upstream-reused LiberNT kernel). Domain S arbitrates
resources and lifecycles. A chroot, proot, container or Android namespace does
not satisfy the "separate kernel" requirement, and the kernels may not be
merged. The host must remain recoverable at every step.

Measurements were taken on the reference machine rather than copied from a
product page (see `multikernel/README.md`, "Isolation decision"). On the
Acer Aspire A315-24P the observed facts are:

| Property | Observed value |
| --- | --- |
| CPU | AMD Ryzen 3 7320U, 4 cores / 8 logical CPUs, AMD-V present |
| Memory | 7,154 MiB visible |
| Firmware | UEFI, Secure Boot disabled |
| GPU | Radeon 610M (`1002:1506`), IOMMU group 11, 1920x1080 eDP |
| Wireless | MT7902 (`14c3:7902`), IOMMU group 10; BT USB `13d3:3594` |
| IOMMU | AMD IOMMU visible under Fedora with 27 groups |
| Android guest payload | Kernel `6.18.21-fidebook #55` has `CONFIG_KVM_AMD=y` and lacks `CONFIG_AMD_IOMMU` |
| Development result | Fedora created a KVM VM and vCPU; Linux 6.18.64 booted with its own PID 1, boot ID and release string |

No static partition layout has been proven on this laptop. No exclusive-core
reservation, interrupt routing or DMA assignment has been validated, and the
Android kernel does not currently expose the IOMMU needed for safe direct
device assignment.

## Decision

Use a **KVM-backed isolation backend** for domain bring-up, with QEMU as the
development supervisor process and the platform's Android Virtualization
Framework (AVF) headless custom-VM interface as the device-side candidate.
Defer a static-partitioning backend (Jailhouse was the research candidate)
until a minimal boot prototype proves it can host the guests without unsafe
device takeover.

## Reasons

1. Independently booted kernels are preserved. Each guest boots its own kernel
   image with its own address space, scheduler, startup log and failure
   boundary. KVM provides virtual vCPUs and devices; it does not link or merge
   the guest kernels.
2. The host stays in control. Domain A keeps ownership of the display,
   keyboard, touchpad, Wi-Fi, Bluetooth, storage, camera, audio and GPU. Guests
   see only emulated devices and brokered services, so one physical driver is
   never bound by two kernels.
3. Static partitioning is unproven here. It would require reserved RAM and
   core layout, interrupt and DMA topology, guest boot adaptations and an
   Android-side IOMMU that the current #55 payload does not enable. Treating a
   plausible IOMMU configuration as proof of safe passthrough would be unsafe.
4. Lifecycle and recovery are demonstrable today. A development guest is a
   disposable host process bounded by startup, request and shutdown timeouts.
   A Linux guest panic ended only that VM; the next launch produced a fresh
   boot ID and the host boot ID did not change.
5. The user-facing experience remains one desktop. Guest applications are
   intended to appear through the existing launcher and taskbar; no visible
   virtual-machine window or control panel is part of the product design.

## What differs from the original design

The specification allowed either a static-partitioning supervisor or a
hardware-accelerated KVM-style backend, and asked for evidence-based selection.
This implementation selects KVM/AVF for the development and probe phases. It
uses virtualization internally, so it does **not** claim the absence of
virtualization; the spec's warning against defining "VM" by the presence of a
separate desktop window is explicitly acknowledged. Static partitioning is not
rejected forever — it is blocked on missing measurements and is revisited only
after a safe prototype exists.

## Consequences

- Extra kernels consume RAM, scheduler time and storage even when idle. Guests
  are opt-in and started only on an explicit command; there is no prewarming
  claim.
- Device passthrough is out of scope. Graphics starts with software-rendered
  surfaces; GPU acceleration, audio sharing and product networking remain
  separate, measured investigations.
- Suspend of all guests is not assumed. If a backend cannot suspend a guest
  transparently, the coordinator must shut it down cleanly and restore on
  demand, with the limitation documented.
- The supervisor-neutral interface (`create_domain`, `verify_image`,
  `assign_resources`, `start_domain`, `stop_domain`, `recover_domain`,
  `map_shared_buffer`, `publish_health`) keeps product services independent of
  the backend so a later static implementation does not force a second rewrite.

## Recovery and rollback

- The ordinary desktop and the installed system keep the normal boot path. The
  experimental AVF payload is included only in a standard Live USB image built
  with `--avf-linux-probe`, and only runs on the stick with `AVF_LINUX_PROBE=1`.
- The pre-existing 1.25 baseline image and its SHA-256 are retained for
  recovery; image building refuses to overwrite existing artifacts without an
  explicit `--force` and never auto-selects a disk device.
- A failed guest boot is bounded by timeouts, leaves the guest disabled rather
  than looping, and never blocks the original Android UI. Safe mode and the
  original boot entry remain available.
- No operation in this design erases or reflashes the user's NVMe. The
  installer's mandatory drive-serial confirmation is unchanged.

## Verification status

- **Measured/verified:** hardware properties above; KVM guest creation;
  independent Linux boot, PID 1, boot ID, static and dynamic ELF, broker launch
  and replay rejection, injected panic and recovery; image checksums and policy
  tests; staged AVF payload checksums.
- **Not yet verified:** device-side AVF launch and permissions on the FideBookOS
  build, LiberNT guest boot, window/input/audio transport, suspend/resume,
  signed updates and real-device release criteria.

## References

- `multikernel/README.md` — measurements, build commands and evidence log
- `multikernel/sources.json` — pinned origins and revisions for both kernels
- `multikernel/status.json` — machine-readable acceptance status
- [KVM API](https://docs.kernel.org/virt/kvm/api.html)
- [Jailhouse design](https://github.com/siemens/jailhouse)
- [Android Virtualization Framework](https://source.android.com/docs/core/virtualization/architecture)
