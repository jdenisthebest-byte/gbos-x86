# FideBookOS 1.0 Stable

<p align="center">
  <img src="usb/branding/fidebookos-logo.png" alt="FideBookOS Logo" width="160">
</p>

**FideBookOS** is a fast, hardware-accelerated Material 3 Desktop Android 17 operating system engineered for modern **AMD Ryzen / Radeon** and **Intel 6th Gen+** x86_64 laptops.

---

## Key Features in FideBookOS 1.0 Stable

- **Complete FideBookOS Visual Identity & Google-Gradient `"F"` Branding:**
  - Google 4-color gradient **`F`** emblem across the **Desktop Dock / Taskbar** (replacing the stock Google `"G"` button via signed static RRO `FideBookLauncherOverlay.apk`), **Settings** (`FideBookSettingsOverlay.apk`), **60 FPS Motion-Blur Boot Animation** (`usb/branding/bootanimation.zip`), **Graphical Boot Menu & Installer**, and **First-Boot Setup Wizard**.
  - Identifies cleanly as **`FideBook`** running **`FideBookOS 1.0 Stable`** across Settings > About, Bluetooth, Quick Share, and Chrome while preserving Google Play / GMS device certification.
  - Ships with a dark-mode Google-gradient silk desktop wallpaper (`usb/branding/wallpaper.jpg`).
- **Material 3 Expressive Laptop Setup Wizard (`FideBookSetup.apk`):**
  - Launches **only on the very first boot** of the laptop (`org.fidebookos.setup`, locked permanently after first boot via `/data/misc/fidebook_oobe_done`, `persist.sys.fidebook.oobe_done=1`, `OOBE_SETUP=0`, and `pm disable`).
  - Guides through Language & Accessibility, live Wi-Fi & Bluetooth pairing, Physical Keyboard & 20ms Touchpad Flick Boost, Laptop Name, live Dark/Light Material 3 Theme preview, GPU Scroll Motion Blur mode, Display Scaling, Built-in Webcam & Audio verification, and Google Account sign-in.
- **Hardware GPU Vulkan 1.4 Multi-Queue + Real-Time 60 FPS Scroll Motion Blur (`vulkan.radv.so`):**
  - Custom Mesa RADV Vulkan 1.4 driver compiled with `-O3 -march=x86-64-v3 -mtune=znver3`, `queueCount=4` per-queue `amdgpu_ctx` multiplexing, `AB24` hardware gralloc, native Vulkan HWUI (`ro.hwui.use_vulkan=true`), and `skiavkthreaded` SurfaceFlinger.
  - Real-time **7-tap directional shutter motion blur** in `radv_QueuePresentKHR` (`tools/radv-android/fidebook_mblur.h`) applied when scrolling in the **App Menu**, **Settings**, and **Control Center** (`persist.fidebook.motion_blur=ui`, preserving crisp status bar & dock and zero ghosting when stationary).
- **Graphical Boot Menu & Graphical SSD Installer (`fidebook-gui`):**
  - Full KMS / UEFI framebuffer graphical UI (`tools/fidebook_gui.c` -> `usb/installer/bin/fidebook-gui`) with mouse, laptop touchpad, and keyboard navigation, 4-color Google gradient progress bars, non-destructive Windows/Linux Dual-Boot installation (`EFI/fidebookos/BOOTX64.EFI`), and graphical drive-serial confirmation before erasing any disk.
- **Full Laptop Hardware Support (`6.18.21-fidebook`):**
  - **Wi-Fi & Bluetooth:** MediaTek **MT7902** PCIe Wi-Fi (`14c3:7902`, `mt7902e.ko`) & USB Bluetooth (`13d3:3594`, `btmtk.ko` + `btusb.ko`), plus Intel, Realtek, Qualcomm Atheros, Broadcom, and Marvell.
  - **Built-in Laptop Webcam:** Automatic UVC camera registration (`04f2:b79c` Chicony ACER HD + generic `/sys/class/video4linux` auto-discovery) and software MJPEG decode (`use_hardware_jpeg_decoder: false` on AMD Radeon, eliminating the Intel-only VAAPI panic).
  - **Audio, Touchpad & Power:** Automatic HDA/SOF soundcard routing (`fidebook-hda-pch` / `fidebook-gen`), 20ms precision touchpad flick tuning, HDA anti-pop power-save tuning, NVMe queue depth optimization, and 15W Ryzen APU `schedutil` TDP sharing.

---

## Build & Flash

```sh
# Build the standard FideBookOS 1.0 Stable Live USB + Graphical Installer image:
sh tools/make_fidebookos_image.sh --output dist/FideBookOS-1.0-Stable.img

# Or build a persistent 64 GB sparse USB/SSD image (MODE=boot):
sh tools/make_fidebookos_image.sh --type looper --data-size 64

# Flash to USB drive:
sudo dd if=dist/FideBookOS-1.0-Stable.img of=/dev/sdX bs=4M status=progress oflag=sync
```

Boot from USB (**F12** / **F2** / **Esc** UEFI boot menu, Secure Boot off) to launch the **FideBookOS Graphical Boot Menu**.

---

## Partition Layout

| Mode | Partitions |
|---|---|
| **Live / Graphical Installer USB** | `p1` `EFI` (`256 MiB` FAT32 `EFI/BOOT/BOOTX64.EFI`), `p2` `FIDEBOOK` (`6.25 GiB` FAT32 `/fidebook/...`) |
| **Clean SSD Install / Looper** | `p1` `FIDE_EFI` (`512 MiB` FAT32), `p2` `FIDESYS` (`8 GiB` FAT32), `p3` `FIDE_META` (`64 MiB` ext4), `p4` `FIDE_DATA` (ext4 `/data`) |
| **Windows / Linux Dual-Boot** | Reuses existing ESP (`EFI/fidebookos/BOOTX64.EFI`) + `FIDESYS` (`8 GiB` FAT32 with `metadata.img`) + `FIDE_DATA` (ext4 `/data`) |

---

## Verification & Test Suites

```sh
sh tools/test_fidebook_release.sh
sh tools/test_gpu_select.sh
sh tools/test_bt_init.sh
sh tools/test_device_model.sh
sh tools/test_audio_config.sh
sh tools/test_native_zygote.sh
sh tools/radv-android/run_hw_test.sh usb/patched/vulkan.radv.so
```
