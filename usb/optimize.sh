#!/system/bin/sh
# FideBookOS 1.25 System, GPU, Liquid Glass, Desktop UI, Wallpaper, Storage & RAM Optimizer

sleep 3

# ==============================================================================
# 1. CPU GOVERNOR & APU TDP BALANCING
# ==============================================================================
# - Software rendering (SwiftShader, ro.fidebook.software_rendering=1): lock CPUs to `performance`.
# - Hardware GPUs (AMD RADV / Intel i915 / xe): select `schedutil` + `balance_performance` so idle CPU
#   cores free shared 15W APU TDP/thermal budget for the integrated Radeon/Intel GPU to boost higher.
if [ "$(getprop ro.fidebook.software_rendering)" = 1 ]; then
    for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        echo performance > "$g" 2>/dev/null
    done
    for e in /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference; do
        echo performance > "$e" 2>/dev/null
    done
else
    AVAIL_GOV=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_available_governors 2>/dev/null)
    TARGET_GOV=performance
    case " $AVAIL_GOV " in
        *" schedutil "*) TARGET_GOV=schedutil ;;
        *" ondemand "*)  TARGET_GOV=ondemand ;;
    esac
    for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        echo "$TARGET_GOV" > "$g" 2>/dev/null
    done
    for e in /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference; do
        echo balance_performance > "$e" 2>/dev/null || echo performance > "$e" 2>/dev/null
    done
fi

# Prevent Realtek/AMD HDA audio codec 1-second sleep speaker pop/click on laptops
if [ -w /sys/module/snd_hda_intel/parameters/power_save ]; then
    echo 0 > /sys/module/snd_hda_intel/parameters/power_save 2>/dev/null
fi

# AMD Radeon (amdgpu) & Intel iGPU low-latency DPM / SMU 3D clock ramp tuning
for gcard in /sys/class/drm/card[0-9]/device; do
    [ -d "$gcard" ] || continue
    echo on > "$gcard/power/control" 2>/dev/null
    if [ -w "$gcard/power_dpm_force_performance_level" ]; then
        echo auto > "$gcard/power_dpm_force_performance_level" 2>/dev/null
    fi
    if [ -w "$gcard/pp_power_profile_mode" ]; then
        echo 1 > "$gcard/pp_power_profile_mode" 2>/dev/null
    fi
done

# AMD Zen CCX / x86 scheduler & printk latency tuning
sysctl -w kernel.timer_migration=0 2>/dev/null
sysctl -w kernel.sched_autogroup_enabled=1 2>/dev/null
sysctl -w kernel.printk="3 3 1 3" 2>/dev/null

# Disable USB autosuspend on input/Bluetooth peripherals so there is zero wake latency
for d in /sys/bus/usb/devices/*/power/control; do
    echo on > "$d" 2>/dev/null
done

# NVMe / SSD low-latency I/O queue tuning (non-rotational flash storage only)
for q in /sys/block/nvme*n*/queue /sys/block/mmcblk*/queue /sys/block/sd*/queue; do
    [ -d "$q" ] || continue
    [ "$(cat "$q/rotational" 2>/dev/null)" = "0" ] || continue
    echo 2 > "$q/rq_affinity" 2>/dev/null
    echo 0 > "$q/nomerges" 2>/dev/null
    echo 256 > "$q/read_ahead_kb" 2>/dev/null
    echo 0 > "$q/iostats" 2>/dev/null
done

# Configure cpusets dynamically to match online thread count (0..N-1)
NUM_CPUS=$(nproc 2>/dev/null || echo 4)
VALID_CPUS="0-$((NUM_CPUS - 1))"
for cs in /dev/cpuset/*/cpus /dev/cpuset/cpus; do
    echo "$VALID_CPUS" > "$cs" 2>/dev/null
done
setprop vendor.sys_tuner.disable_cpuset_config true

# Stop OEM touchpad inhibitor busy loop
stop touchpad-inhibitor 2>/dev/null

# Suppress drmhwc log spam
setprop log.tag.drmhwc WARN
setprop persist.log.tag.drmhwc WARN

# ==============================================================================
# 2. FIDEBOOKOS 1.25 BRANDING OVERLAYS, LIQUID GLASS, WALLPAPER & DESKTOP UI
# ==============================================================================
mkdir -p -m 0777 /data/local /data/local/tmp /data/local/tmp/fidebook_oobe 2>/dev/null
chmod 0777 /data/local /data/local/tmp/fidebook_oobe 2>/dev/null
chmod 01777 /data/local/tmp 2>/dev/null

# Ensure FideBookOS Dock ("F" icon) and Settings branding RRO overlays are active for all users
if [ "$(getprop persist.fidebook.rro_rev)" != "125_r2" ]; then
    for ov in org.fidebookos.launcher.overlay org.fidebookos.settings.overlay \
              org.fidebookos.glass.framework org.fidebookos.glass.launcher org.fidebookos.glass.systemui; do
        cmd overlay disable --user 0 "$ov" 2>/dev/null
        cmd overlay disable --user 10 "$ov" 2>/dev/null
    done
    setprop persist.fidebook.rro_rev 125_r2 2>/dev/null
fi
for ov in org.fidebookos.launcher.overlay org.fidebookos.settings.overlay; do
    cmd overlay enable --user 0 "$ov" 2>/dev/null
    cmd overlay enable --user 10 "$ov" 2>/dev/null
done

# Apply FideBookOS 1.25 Liquid Glass RROs (Taskbar, Control Center & App Menu) matching user preference
LG_PROP=$(getprop persist.fidebook.liquid_glass)
if [ "$(getprop ro.fidebook.software_rendering)" = 1 ] || [ "$LG_PROP" = "0" ] || [ "$LG_PROP" = "off" ]; then
    for ov in org.fidebookos.glass.framework org.fidebookos.glass.launcher org.fidebookos.glass.systemui; do
        cmd overlay disable --user 0 "$ov" 2>/dev/null
        cmd overlay disable --user 10 "$ov" 2>/dev/null
    done
else
    for ov in org.fidebookos.glass.framework org.fidebookos.glass.launcher org.fidebookos.glass.systemui; do
        cmd overlay enable --user 0 "$ov" 2>/dev/null
        cmd overlay enable --user 10 "$ov" 2>/dev/null
    done
fi

# Install default FideBookOS Google-Gradient Silk Wallpaper once per /data (preserves user changes later)
WP=/postinstall/fidebook/branding/wallpaper.jpg
if [ -f "$WP" ]; then
    cp "$WP" /data/local/tmp/fidebook_wallpaper.jpg 2>/dev/null
    chmod 0644 /data/local/tmp/fidebook_wallpaper.jpg 2>/dev/null
fi
if [ -f "$WP" ] && [ "$(getprop persist.fidebook.wallpaper_set)" != 1 ]; then
    for u in 0 10; do
        if [ -d "/data/system/users/$u" ]; then
            cp "$WP" "/data/system/users/$u/wallpaper_orig" 2>/dev/null
            cp "$WP" "/data/system/users/$u/wallpaper" 2>/dev/null
            chown system:system "/data/system/users/$u/wallpaper_orig" "/data/system/users/$u/wallpaper" 2>/dev/null
            chmod 0600 "/data/system/users/$u/wallpaper_orig" "/data/system/users/$u/wallpaper" 2>/dev/null
            restorecon "/data/system/users/$u/wallpaper_orig" "/data/system/users/$u/wallpaper" 2>/dev/null
        fi
    done
    setprop persist.fidebook.wallpaper_set 1 2>/dev/null
fi

# Window frosted blurs, smooth 0.85x spring motion transitions, predictive back & desktop windowing
if [ "$(getprop ro.fidebook.software_rendering)" = 1 ]; then
    settings put global disable_window_blurs 1 2>/dev/null
    cmd window disable-blur 1 2>/dev/null
    setprop persist.sys.sf.disable_blurs 1 2>/dev/null
    settings put global window_animation_scale 0 2>/dev/null
    settings put global transition_animation_scale 0 2>/dev/null
    settings put global animator_duration_scale 0 2>/dev/null
elif [ "$(getprop persist.fidebook.ui_tuned)" != 1 ]; then
    settings put global disable_window_blurs 0 2>/dev/null
    cmd window disable-blur 0 2>/dev/null
    setprop persist.sys.sf.disable_blurs 0 2>/dev/null
    # Crisp 0.85x spring animation cadence + hardware scroll motion blur
    settings put global window_animation_scale 0.85 2>/dev/null
    settings put global transition_animation_scale 0.85 2>/dev/null
    settings put global animator_duration_scale 0.85 2>/dev/null
    settings put global enable_freeform_support 1 2>/dev/null
    settings put global force_resizable_activities 1 2>/dev/null
    settings put global enable_non_resizable_multi_window 1 2>/dev/null
    setprop persist.wm.debug.predictive_back 1 2>/dev/null
    setprop persist.wm.debug.predictive_back_anim 1 2>/dev/null
    setprop persist.fidebook.ui_tuned 1 2>/dev/null
fi

# ==============================================================================
# 3. VM & MEMORY STUTTER PREVENTION (Stable Release Tuning)
# ==============================================================================
swapoff -a 2>/dev/null
if [ -e /sys/block/zram0/reset ]; then
    echo 1 > /sys/block/zram0/reset 2>/dev/null
fi
rm -rf /data/per_boot/zram_swap /data/vendor/swap 2>/dev/null

sysctl -w vm.swappiness=0 2>/dev/null
sysctl -w vm.page-cluster=0 2>/dev/null
sysctl -w vm.compaction_proactiveness=0 2>/dev/null
sysctl -w vm.watermark_scale_factor=125 2>/dev/null
sysctl -w vm.dirty_background_ratio=5 2>/dev/null
sysctl -w vm.dirty_ratio=12 2>/dev/null
sysctl -w vm.vfs_cache_pressure=80 2>/dev/null

# ==============================================================================
# 4. OPTIMIZE HEADLESS USER 0 (Frees 2.5 - 3.0 GB of RAM; User 10 stays 100% intact)
# ==============================================================================
USER0_BLOAT="
com.google.android.apps.messaging
com.google.android.apps.photos
com.google.android.youtube
com.google.android.keep
com.google.android.apps.recorder
com.google.android.apps.bard
com.google.android.retaildemo
com.google.android.federatedcompute
com.google.android.ondevicepersonalization.services
com.google.android.aicore
com.google.android.marvin.talkback
com.google.android.googlequicksearchbox
com.android.vending
com.android.chrome
"
for pkg in $USER0_BLOAT; do
    am force-stop --user 0 "$pkg" 2>/dev/null
    pm disable-user --user 0 "$pkg" 2>/dev/null
done

# ==============================================================================
# 5. DISABLE GLOBAL SYSTEM TELEMETRY & NON-LAPTOP STUBS
# ==============================================================================
GLOBAL_BLOAT="
com.google.android.retaildemo
com.google.android.federatedcompute
com.google.android.ondevicepersonalization.services
com.google.android.snapshotservice
com.android.simappdialog
com.android.emergency
com.android.eyedropper
"
for pkg in $GLOBAL_BLOAT; do
    am force-stop "$pkg" 2>/dev/null
    pm disable-user --user 10 "$pkg" 2>/dev/null
done

# ==============================================================================
# 6. DESKTOP MULTITASKING & UI THREAD PRIORITY
# ==============================================================================
setprop persist.sys.max_cached_processes 64
setprop ro.sys.fw.bg_apps_limit 64
setprop sys.use_fifo_ui 1

pm grant --user 10 com.google.ambient.streaming android.permission.ACCESS_LOCAL_NETWORK 2>/dev/null

sync
