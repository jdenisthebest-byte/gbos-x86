#!/bin/sh
# Build Mesa's AMD Vulkan driver (RADV) as an optimized Android vendor Vulkan HAL ("vulkan.<name>.so", x86_64-v3) with the NDK,
# for AMD Ryzen / Radeon GPUs. Google's image only has an Intel Vulkan driver; hook.sh binds the result over
# /vendor/lib64/hw/vulkan.intel.so and enables native Vulkan HWUI + SurfaceFlinger skiavkthreaded.
#
#   tools/radv-android/build.sh [OUT_DIR]
#
# Needs no device libraries: Mesa's `android-stub` option links against stub liblog/libcutils/libhardware/libnativewindow/libsync (their
# real versions on the device are used at run time); only the AOSP headers are needed, which tools/swiftshader-android/build.sh
# already fetched into the docker volume gbos-swsr (run that once first, or let this script fetch them: same pinned commits).
# When gbos-swsr already holds Android NDK r30, AOSP headers, Mesa b888682c (+ subprojects/expat), and libdrm 2.4.133, this script runs
# completely offline with zero network downloads.
# No LLVM: RADV compiles shaders with its own ACO compiler, built here with -O3 -march=x86-64-v3 -mtune=znver3 (AVX2/BMI2/FMA/POPCNT)
# and multi-queue GFX context multiplexing (queueCount = 4 on RADV_QUEUE_GENERAL).
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${1:-$HERE/../../build/radv}; mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
if ! docker image inspect gbos-radvbuild >/dev/null 2>&1 || [ "${REBUILD_IMAGE:-0}" = 1 ]; then
  docker build --platform linux/amd64 -q -t gbos-radvbuild - <<'DOCKERFILE' >/dev/null
FROM --platform=linux/amd64 debian:trixie-slim
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends curl ca-certificates unzip git ninja-build meson pkgconf bison flex \
    python3 python3-mako python3-yaml python3-packaging python3-ply glslang-tools xz-utils make file binutils build-essential cmake >/dev/null && rm -rf /var/lib/apt/lists/*
WORKDIR /w
DOCKERFILE
fi
docker volume create gbos-swsr >/dev/null
docker run --rm --platform linux/amd64 -e KEEP_BUILD="${KEEP_BUILD:-0}" -v gbos-swsr:/w -v "$HERE":/h:ro -v "$OUT":/out gbos-radvbuild sh -ec '
  cd /w
  NDK=/w/android-ndk-r30
  if [ ! -d $NDK ]; then
    curl -fL --retry 5 -o ndk.zip https://dl.google.com/android/repository/android-ndk-r30-linux.zip
    echo "5107f898313790e449e87eee2183d9a20602dee9  ndk.zip" | sha1sum -c -
    unzip -q ndk.zip
  fi
  # AOSP headers (same pinned commits as tools/swiftshader-android/build.sh)
  mkdir -p aosp && cd aosp
  get() { n=$1; u=$2; s=$3; shift 3
    [ -d $n ] || { git init -q $n; git -C $n remote add origin $u; git -C $n config core.sparseCheckout true
      for p in "$@"; do echo "/$p/" >> $n/.git/info/sparse-checkout; done
      git -C $n fetch -q --depth 1 --filter=blob:none origin $s; git -C $n checkout -q FETCH_HEAD; }; }
  B=https://android.googlesource.com
  get libhardware $B/platform/hardware/libhardware 7e08958a6cbe2b02c9d80a66fba68fd8a864d73d include include_all
  get core $B/platform/system/core a3b721a32242006b59cb12bd62c9133632af3a2d libcutils/include libsync/include libsystem/include libutils/include liblog/include libvndksupport/include
  get native $B/platform/frameworks/native 4f463a6b1de9198963dc6aff74154a504ba3f8f6 libs/nativewindow/include libs/arect/include vulkan/include
  cd /w
  A=/w/aosp
  INC="$A/libhardware/include:$A/libhardware/include_all:$A/core/libcutils/include:$A/core/libsync/include:$A/core/libsystem/include:$A/core/libutils/include:$A/core/liblog/include:$A/core/libvndksupport/include:$A/native/libs/nativewindow/include:$A/native/libs/arect/include:$A/native/vulkan/include"
  export CPLUS_INCLUDE_PATH=$INC C_INCLUDE_PATH=$INC
  # Mesa and libdrm, pinned; reuse cached commits in gbos-swsr without network traffic when already present.
  # 26.2.5 lacks radv/android deferred swapchain binding (f7a95102, main only): it crashes in radv_BindImageMemory2
  MESA_TAG=b888682cba909c477f405e377cee881ca68e289d
  DRM_TAG=libdrm-2.4.133
  if [ -d mesa/.git ]; then
    git -C mesa cat-file -e "$MESA_TAG^{commit}" 2>/dev/null || git -C mesa fetch -q --depth 1 origin $MESA_TAG
    git -C mesa checkout -q -f $MESA_TAG
    git -C mesa clean -fdx -e subprojects/packagecache -e "subprojects/expat-*"
  else
    rm -rf mesa
    git init -q mesa
    git -C mesa fetch -q --depth 1 https://gitlab.freedesktop.org/mesa/mesa.git $MESA_TAG
    git -C mesa checkout -q -f FETCH_HEAD
  fi
  if [ -d drm/.git ]; then
    git -C drm cat-file -e "$DRM_TAG^{commit}" 2>/dev/null || git -C drm fetch -q --depth 1 origin tag $DRM_TAG
    git -C drm checkout -q -f $DRM_TAG
    git -C drm clean -fdx
  else
    rm -rf drm
    git clone -q --depth 1 --branch $DRM_TAG https://gitlab.freedesktop.org/mesa/drm.git drm
  fi
  TC=$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin
  SDK=34
  # All AMD Ryzen CPUs (Zen 1..5) and Google Android 17 x86_64 baseline support x86-64-v3 (AVX2, BMI1/2, FMA, LZCNT, POPCNT, F16C).
  OPT_FLAGS="-O3 -march=x86-64-v3 -mtune=znver3 -ffunction-sections -fdata-sections"
  LD_OPT_FLAGS="-Wl,-O3 -Wl,--icf=safe -Wl,--gc-sections"
  cat > cross.txt <<EOF
[binaries]
ar = "$TC/llvm-ar"
c = ["$TC/x86_64-linux-android$SDK-clang", "-O3", "-march=x86-64-v3", "-mtune=znver3", "-ffunction-sections", "-fdata-sections", "-fno-exceptions", "-fno-unwind-tables", "-fno-asynchronous-unwind-tables"]
cpp = ["$TC/x86_64-linux-android$SDK-clang++", "-O3", "-march=x86-64-v3", "-mtune=znver3", "-ffunction-sections", "-fdata-sections", "-fno-exceptions", "-fno-unwind-tables", "-fno-asynchronous-unwind-tables", "-static-libstdc++"]
c_ld = "lld"
cpp_ld = "lld"
strip = "$TC/llvm-strip"
pkg-config = "pkgconf"
[host_machine]
system = "android"
cpu_family = "x86_64"
cpu = "x86_64"
endian = "little"
[properties]
needs_exe_wrapper = true
EOF
  # meson wants single quotes in machine files
  tr "\042" "\047" < cross.txt > cross.tmp && mv cross.tmp cross.txt
  # libdrm with amdgpu (static, so the HAL has no extra .so to ship)
  rm -rf /w/drm-b /w/sys; mkdir -p /w/sys
  meson setup drm-b drm --cross-file cross.txt --buildtype=release -Doptimization=3 --prefix=/w/sys --libdir=lib --default-library=static \
    -Dintel=disabled -Dradeon=disabled -Damdgpu=enabled \
    -Dnouveau=disabled -Dvmwgfx=disabled -Dfreedreno=disabled -Dvc4=disabled -Detnaviv=disabled -Dexynos=disabled -Domap=disabled -Dtegra=disabled \
    -Dudev=false -Dcairo-tests=disabled -Dvalgrind=disabled -Dtests=false -Dman-pages=disabled -Dinstall-test-programs=false >/w/drm-setup.log 2>&1 || { tail -30 /w/drm-setup.log; exit 1; }
  ninja -C drm-b install >/w/drm-build.log 2>&1 || { tail -30 /w/drm-build.log; exit 1; }
  export PKG_CONFIG_PATH=/w/sys/lib/pkgconfig PKG_CONFIG_LIBDIR=/w/sys/lib/pkgconfig
  cd mesa
  # Compile FideBookOS GPU Scroll Motion Blur SPIR-V shaders and stage header
  mkdir -p /tmp/fb_spv
  cat > /tmp/fb_spv/est.comp << "GLSL1"
#version 450
layout(local_size_x = 32) in;
layout(set = 0, binding = 0, rgba8) readonly uniform image2D u_cur;
layout(set = 0, binding = 1, rgba8) readonly uniform image2D u_hist;
layout(set = 0, binding = 2) buffer VelBuf { ivec4 vel; } b_vel;
layout(push_constant) uniform PC { ivec2 dims; } pc;
shared float s_sad[32];
const ivec2 CANDS[25] = ivec2[25](
    ivec2(0, 0),
    ivec2(0, -6), ivec2(0, 6), ivec2(0, -10), ivec2(0, 10),
    ivec2(0, -15), ivec2(0, 15), ivec2(0, -22), ivec2(0, 22),
    ivec2(0, -30), ivec2(0, 30), ivec2(0, -40), ivec2(0, 40),
    ivec2(0, -52), ivec2(0, 52), ivec2(0, -66), ivec2(0, 66),
    ivec2(-10, 0), ivec2(10, 0), ivec2(-20, 0), ivec2(20, 0),
    ivec2(-34, 0), ivec2(34, 0), ivec2(-50, 0), ivec2(50, 0)
);
void main() {
    uint tid = gl_LocalInvocationID.x;
    if (tid < 25u) {
        ivec2 d = CANDS[tid];
        float acc = 0.0;
        for (int gy = 0; gy < 8; gy++) {
            int y = int(float(pc.dims.y) * (0.24 + 0.52 * (float(gy) / 7.0)));
            int hy = clamp(y + d.y, 60, pc.dims.y - 76);
            for (int gx = 0; gx < 8; gx++) {
                int x = int(float(pc.dims.x) * (0.24 + 0.52 * (float(gx) / 7.0)));
                int hx = clamp(x + d.x, 16, pc.dims.x - 17);
                vec3 c0 = imageLoad(u_cur, ivec2(x, y)).rgb;
                vec3 c1 = imageLoad(u_hist, ivec2(hx, hy)).rgb;
                acc += abs(c0.r - c1.r) + abs(c0.g - c1.g) + abs(c0.b - c1.b);
            }
        }
        s_sad[tid] = acc;
    }
    barrier();
    if (tid == 0u) {
        float sad0 = s_sad[0];
        uint best_i = 0u;
        float best_sad = sad0;
        for (uint i = 1u; i < 25u; i++) {
            if (s_sad[i] < best_sad) {
                best_sad = s_sad[i];
                best_i = i;
            }
        }
        if (sad0 > 1.8 && best_i != 0u && best_sad < sad0 * 0.65) {
            ivec2 bd = CANDS[best_i];
            int bx = clamp(int(round(float(bd.x) * 0.28)), -9, 9);
            int by = clamp(int(round(float(bd.y) * 0.28)), -9, 9);
            b_vel.vel = ivec4(bx, by, 1, 0);
        } else {
            b_vel.vel = ivec4(0, 0, 0, 0);
        }
    }
}
GLSL1
  cat > /tmp/fb_spv/apply.comp << "GLSL2"
#version 450
layout(local_size_x = 16, local_size_y = 16) in;
layout(set = 0, binding = 0, rgba8) readonly uniform image2D u_cur;
layout(set = 0, binding = 1, rgba8) writeonly uniform image2D u_hist_out;
layout(set = 0, binding = 2) readonly buffer VelBuf { ivec4 vel; } b_vel;
layout(set = 0, binding = 3, rgba8) writeonly uniform image2D u_out;
layout(push_constant) uniform PC { ivec2 dims; } pc;
const float W[7] = float[7](0.06, 0.12, 0.20, 0.24, 0.20, 0.12, 0.06);
void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (p.x >= pc.dims.x || p.y >= pc.dims.y) return;
    vec4 center = imageLoad(u_cur, p);
    imageStore(u_hist_out, p, center);
    ivec2 v = b_vel.vel.xy;
    if ((v.x == 0 && v.y == 0) || p.y < 56 || p.y >= pc.dims.y - 72) {
        imageStore(u_out, p, center);
        return;
    }
    vec3 sum_rgb = vec3(0.0);
    for (int k = -3; k <= 3; k++) {
        ivec2 off = ivec2(round(vec2(v) * (float(k) / 3.0)));
        ivec2 sp = clamp(p + off, ivec2(0, 56), ivec2(pc.dims.x - 1, pc.dims.y - 73));
        sum_rgb += imageLoad(u_cur, sp).rgb * W[k + 3];
    }
    imageStore(u_out, p, vec4(sum_rgb, center.a));
}
GLSL2
  glslangValidator -V --vn fidebook_mblur_est_spv /tmp/fb_spv/est.comp -o /tmp/fb_spv/est.h >/dev/null
  glslangValidator -V --vn fidebook_mblur_apply_spv /tmp/fb_spv/apply.comp -o /tmp/fb_spv/apply.h >/dev/null
  cat /tmp/fb_spv/est.h /tmp/fb_spv/apply.h > src/amd/vulkan/fidebook_mblur_spirv.h
  cp /h/fidebook_mblur.h src/amd/vulkan/fidebook_mblur.h
  python3 /h/patch_mesa.py
  PATCH_HASH=$(cat /h/patch_mesa.py /h/fidebook_mblur.h | sha256sum | cut -d" " -f1)
  BUILD_KEY="$MESA_TAG-$DRM_TAG-fidebook-vk14-mq4-mblur-$PATCH_HASH"
  if [ ! -f /w/mesa-build-key ] || [ "$(cat /w/mesa-build-key)" != "$BUILD_KEY" ]; then
    rm -rf /w/mesa-b
  fi
  [ "${KEEP_BUILD:-0}" = 1 ] || rm -rf /w/mesa-b
  WRAP_OPT=
  [ -d subprojects/expat-2.5.0 ] && WRAP_OPT="--wrap-mode=nodownload"
  [ -d /w/mesa-b ] || meson setup /w/mesa-b . $WRAP_OPT --cross-file /w/cross.txt --prefix=/w/mesa-out --buildtype=release -Doptimization=3 -Db_ndebug=true -Dstrip=true \
    -Dc_args="-I/w/sys/include -I/w/sys/include/libdrm $OPT_FLAGS" -Dcpp_args="-I/w/sys/include -I/w/sys/include/libdrm $OPT_FLAGS" \
    -Dc_link_args="$LD_OPT_FLAGS" -Dcpp_link_args="$LD_OPT_FLAGS" \
    -Dplatforms=android -Dandroid-stub=true -Dandroid-strict=false -Dplatform-sdk-version=$SDK -Dandroid-libbacktrace=disabled -Dcpp_rtti=false \
    -Dvulkan-drivers=amd -Dgallium-drivers= -Dllvm=disabled -Dopengl=false -Dgles1=disabled -Dgles2=disabled -Degl=disabled -Dgbm=disabled -Dglx=disabled \
    -Dglvnd=disabled -Dvalgrind=disabled -Dlibunwind=disabled -Dlmsensors=disabled -Dshader-cache=enabled -Dbuild-tests=false -Dvulkan-layers= \
    -Dvideo-codecs= -Dgallium-va=disabled -Dxlib-lease=disabled -Dzstd=disabled -Dperfetto=false -Dmicrosoft-clc=disabled \
    -Dintel-rt=disabled -Dteflon=false -Dgallium-rusticl=false -Dtools= >/w/mesa-setup.log 2>&1 || { tail -60 /w/mesa-setup.log; exit 1; }
  echo "$BUILD_KEY" > /w/mesa-build-key
  ninja -C /w/mesa-b -j"$(nproc)" >/w/mesa-build.log 2>&1 || { tail -60 /w/mesa-build.log; exit 1; }
  find /w/mesa-b -name "libvulkan_radeon.so" -exec ls -l {} \;
  F=$(find /w/mesa-b -name "libvulkan_radeon.so" | head -n 1)
  $TC/llvm-strip --strip-unneeded -o /out/vulkan.radv.so "$F"
  ls -l /out/vulkan.radv.so; sha256sum /out/vulkan.radv.so
'
