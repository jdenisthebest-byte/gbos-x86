#!/bin/sh
# Build Mesa's AMD Vulkan driver (RADV) as an optimized Android vendor Vulkan HAL ("vulkan.<name>.so", x86_64-v3) with the NDK,
# for AMD Ryzen / Radeon GPUs. Google's image only has an Intel Vulkan driver; hook.sh binds the result over
# /vendor/lib64/hw/vulkan.intel.so and enables native Vulkan HWUI + SurfaceFlinger skiavkthreaded.
#
#   tools/radv-android/build.sh [OUT_DIR]
#
# Includes FideBookOS 1.25 GPU shaders:
#   - Hardware UI Scroll Motion Blur (est.comp + apply.comp, 9-tap Gaussian shutter)
#   - Hardware Liquid Glass Cross-Window Refraction (glass_detect.comp + glass_apply.comp,
#     Kyant0/AndroidLiquidGlass + styropyr0/Prismal SDF meniscus Snell refraction & dispersion)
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
NET_OPT=
docker run --rm --network none -v gbos-swsr:/w gbos-radvbuild sh -c '[ -d /w/android-ndk-r30 ] && [ -d /w/mesa/.git ] && [ -d /w/drm/.git ] && [ -d /w/aosp/native ]' 2>/dev/null && NET_OPT="--network none"
docker run --rm $NET_OPT --platform linux/amd64 -e KEEP_BUILD="${KEEP_BUILD:-0}" -v gbos-swsr:/w -v "$HERE":/h:ro -v "$OUT":/out gbos-radvbuild sh -ec '
  cd /w
  NDK=/w/android-ndk-r30
  if [ ! -d $NDK ]; then
    curl -fL --retry 5 -o ndk.zip https://dl.google.com/android/repository/android-ndk-r30-linux.zip
    echo "5107f898313790e449e87eee2183d9a20602dee9  ndk.zip" | sha1sum -c -
    unzip -q ndk.zip
  fi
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
  tr "\042" "\047" < cross.txt > cross.tmp && mv cross.tmp cross.txt
  rm -rf /w/drm-b /w/sys; mkdir -p /w/sys
  meson setup drm-b drm --cross-file cross.txt --buildtype=release -Doptimization=3 --prefix=/w/sys --libdir=lib --default-library=static \
    -Dintel=disabled -Dradeon=disabled -Damdgpu=enabled \
    -Dnouveau=disabled -Dvmwgfx=disabled -Dfreedreno=disabled -Dvc4=disabled -Detnaviv=disabled -Dexynos=disabled -Domap=disabled -Dtegra=disabled \
    -Dudev=false -Dcairo-tests=disabled -Dvalgrind=disabled -Dtests=false -Dman-pages=disabled -Dinstall-test-programs=false >/w/drm-setup.log 2>&1 || { tail -30 /w/drm-setup.log; exit 1; }
  ninja -C drm-b install >/w/drm-build.log 2>&1 || { tail -30 /w/drm-build.log; exit 1; }
  export PKG_CONFIG_PATH=/w/sys/lib/pkgconfig PKG_CONFIG_LIBDIR=/w/sys/lib/pkgconfig
  cd mesa
  mkdir -p /tmp/fb_spv

  # 1. Scroll Motion Blur Velocity Estimator (est.comp)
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
            int y = int(float(pc.dims.y) * (0.20 + 0.58 * (float(gy) / 7.0)));
            int hy = clamp(y + d.y, 56, pc.dims.y - 74);
            for (int gx = 0; gx < 8; gx++) {
                int x = int(float(pc.dims.x) * (0.18 + 0.64 * (float(gx) / 7.0)));
                int hx = clamp(x + d.x, 12, pc.dims.x - 13);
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
        if (sad0 > 0.22 && best_i != 0u && best_sad < sad0 * 0.78) {
            ivec2 bd = CANDS[best_i];
            int bx = clamp(int(round(float(bd.x) * 0.34)), -12, 12);
            int by = clamp(int(round(float(bd.y) * 0.34)), -12, 12);
            b_vel.vel = ivec4(bx, by, 1, 0);
        } else {
            b_vel.vel = ivec4(0, 0, 0, 0);
        }
    }
}
GLSL1

  # 2. Scroll Motion Blur 9-Tap Shutter Filter (apply.comp)
  cat > /tmp/fb_spv/apply.comp << "GLSL2"
#version 450
layout(local_size_x = 16, local_size_y = 16) in;
layout(set = 0, binding = 0, rgba8) readonly uniform image2D u_cur;
layout(set = 0, binding = 1, rgba8) writeonly uniform image2D u_hist_out;
layout(set = 0, binding = 2) readonly buffer VelBuf { ivec4 vel; } b_vel;
layout(set = 0, binding = 3, rgba8) writeonly uniform image2D u_out;
layout(push_constant) uniform PC { ivec2 dims; } pc;
const float W[9] = float[9](0.04, 0.08, 0.12, 0.16, 0.20, 0.16, 0.12, 0.08, 0.04);
void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (p.x >= pc.dims.x || p.y >= pc.dims.y) return;
    vec4 center = imageLoad(u_cur, p);
    imageStore(u_hist_out, p, center);
    ivec2 v = b_vel.vel.xy;
    if ((v.x == 0 && v.y == 0) || p.y < 52 || p.y >= pc.dims.y - 72) {
        imageStore(u_out, p, center);
        return;
    }
    vec4 sum_rgba = vec4(0.0);
    for (int k = -4; k <= 4; k++) {
        ivec2 off = ivec2(round(vec2(v) * (float(k) / 4.0)));
        ivec2 sp = clamp(p + off, ivec2(0, 52), ivec2(pc.dims.x - 1, pc.dims.y - 73));
        sum_rgba += imageLoad(u_cur, sp) * W[k + 4];
    }
    imageStore(u_out, p, vec4(sum_rgba.rgb, max(center.a, sum_rgba.a)));
}
GLSL2

  # 3. Liquid Glass Multi-Panel Bounding-Box Detector (glass_detect.comp)
  cat > /tmp/fb_spv/glass_detect.comp << "GLSL3"
#version 450
layout(local_size_x = 256) in;
layout(set = 0, binding = 0, rgba8) readonly uniform image2D u_ov0;
layout(set = 0, binding = 1, rgba8) readonly uniform image2D u_ov1;
layout(set = 0, binding = 2, rgba8) readonly uniform image2D u_ov2;
layout(set = 0, binding = 3) buffer BoxBuf {
    uvec4 hdr;
    ivec4 rects[8];
    vec4  params[8];
} b_boxes;
layout(push_constant) uniform PC {
    ivec2 dims;
    int ov_count;
    int level;
} pc;

shared uint s_dock_x0;
shared uint s_dock_y0;
shared uint s_dock_x1;
shared uint s_dock_y1;
shared uint s_dock_hits;
shared uint s_col_hits[1024];
shared uint s_col_y0[1024];
shared uint s_col_y1[1024];
shared uint s_num_rects;

vec4 load_ov(int k, ivec2 c) {
    if (k == 0) return imageLoad(u_ov0, c);
    if (k == 1) return imageLoad(u_ov1, c);
    return imageLoad(u_ov2, c);
}

bool is_taskbar_carrier(vec4 v) {
    if (v.a < 0.94) return false;
    /* Matches FideBookGlassLauncherOverlay taskbar_background (#111927 dark / #EBF3FF light) in RGBA or BGRA */
    vec3 dark_rgba  = vec3(17.0 / 255.0, 25.0 / 255.0, 39.0 / 255.0);
    vec3 dark_bgra  = vec3(39.0 / 255.0, 25.0 / 255.0, 17.0 / 255.0);
    vec3 light_rgba = vec3(235.0 / 255.0, 243.0 / 255.0, 1.0);
    vec3 light_bgra = vec3(1.0, 243.0 / 255.0, 235.0 / 255.0);
    vec3 d0 = abs(v.rgb - dark_rgba);
    vec3 d1 = abs(v.rgb - dark_bgra);
    vec3 l0 = abs(v.rgb - light_rgba);
    vec3 l1 = abs(v.rgb - light_bgra);
    float err = min(min(max(d0.r, max(d0.g, d0.b)), max(d1.r, max(d1.g, d1.b))),
                    min(max(l0.r, max(l0.g, l0.b)), max(l1.r, max(l1.g, l1.b))));
    return err <= 0.036;
}

bool is_translucent_carrier(vec4 v) {
    /* Matches Control Center panel, inner QS tiles, Notification Shade & App Menu (0.085..0.50) */
    return v.a >= 0.085 && v.a <= 0.50;
}

void main() {
    uint tid = gl_LocalInvocationID.x;
    int gw = min((pc.dims.x + 3) / 4, 1024);
    int gh = (pc.dims.y + 3) / 4;
    int dock_split_y = max(pc.dims.y - 148, pc.dims.y * 4 / 5);

    if (tid == 0u) {
        s_num_rects = 0u;
    }
    barrier();

    for (int k = 0; k < pc.ov_count && k < 3; k++) {
        if (tid == 0u) {
            s_dock_x0 = 99999u;
            s_dock_y0 = 99999u;
            s_dock_x1 = 0u;
            s_dock_y1 = 0u;
            s_dock_hits = 0u;
        }
        for (uint c = tid; c < uint(gw); c += 256u) {
            s_col_hits[c] = 0u;
            s_col_y0[c] = 99999u;
            s_col_y1[c] = 0u;
        }
        barrier();

        /* Check if top-center of this overlay is transparent (identifies standalone Taskbar overlay) */
        vec4 top_probe = load_ov(k, ivec2(pc.dims.x / 2, max(32, pc.dims.y / 3)));
        bool allow_opaque_dock = (top_probe.a < 0.55);

        uint total_cells = uint(gw * gh);
        for (uint idx = tid; idx < total_cells; idx += 256u) {
            int gx = int(idx % uint(gw));
            int gy = int(idx / uint(gw));
            ivec2 px = ivec2(min(gx * 4 + 1, pc.dims.x - 1), min(gy * 4 + 1, pc.dims.y - 1));
            vec4 v = load_ov(k, px);
            bool trans_hit = is_translucent_carrier(v);
            bool dock_carrier_hit = allow_opaque_dock && (px.y >= dock_split_y) && is_taskbar_carrier(v);
            if (trans_hit || dock_carrier_hit) {
                if (px.y >= dock_split_y) {
                    atomicMin(s_dock_x0, uint(gx * 4));
                    atomicMax(s_dock_x1, uint(min(gx * 4 + 4, pc.dims.x)));
                    atomicMin(s_dock_y0, uint(gy * 4));
                    atomicMax(s_dock_y1, uint(min(gy * 4 + 4, pc.dims.y)));
                    atomicAdd(s_dock_hits, 1u);
                } else if (trans_hit && px.y >= 24) {
                    atomicAdd(s_col_hits[gx], 1u);
                    atomicMin(s_col_y0[gx], uint(gy * 4));
                    atomicMax(s_col_y1[gx], uint(min(gy * 4 + 4, dock_split_y)));
                }
            }
        }
        barrier();

        if (tid == 0u) {
            /* 1. Taskbar / Dock capsule or persistent bar */
            if (s_dock_hits >= 12u && s_dock_x1 > s_dock_x0 + 100u && s_dock_y1 > s_dock_y0 + 24u && s_num_rects < 8u) {
                int x0 = int(s_dock_x0);
                int y0 = int(s_dock_y0);
                int x1 = int(s_dock_x1);
                int y1 = int(s_dock_y1);
                float h_box = float(y1 - y0);
                float rad = (x1 - x0 >= pc.dims.x - 16) ? 20.0 : min(26.0, h_box * 0.48);
                float bev = max(22.0, min(34.0, h_box * 0.52));
                uint slot = s_num_rects++;
                b_boxes.rects[slot] = ivec4(x0, y0, x1, y1);
                b_boxes.params[slot] = vec4(rad, bev, 1.0, float(k));
            }

            /* 2. Upper panels: Control Center (Quick Settings), Notification Shade, and App Menu */
            int c = 0;
            while (c < gw && s_num_rects < 8u) {
                if (s_col_hits[c] < 4u) {
                    c++;
                    continue;
                }
                int c_start = c;
                int c_end = c;
                uint min_y = s_col_y0[c];
                uint max_y = s_col_y1[c];
                uint sum_hits = s_col_hits[c];
                c++;
                while (c < gw) {
                    if (s_col_hits[c] >= 4u) {
                        c_end = c;
                        min_y = min(min_y, s_col_y0[c]);
                        max_y = max(max_y, s_col_y1[c]);
                        sum_hits += s_col_hits[c];
                        c++;
                    } else {
                        /* Bridge internal gaps <= 6 grid cols (24px) inside QS tile grids */
                        int look = 1;
                        bool bridge = false;
                        while (look <= 6 && (c + look) < gw) {
                            if (s_col_hits[c + look] >= 4u) {
                                bridge = true;
                                break;
                            }
                            look++;
                        }
                        if (bridge) {
                            c += look;
                        } else {
                            break;
                        }
                    }
                }
                int x0 = c_start * 4;
                int x1 = min((c_end + 1) * 4, pc.dims.x);
                int y0 = int(min_y);
                int y1 = int(max_y);
                if ((x1 - x0) >= 160 && (y1 - y0) >= 100 && sum_hits >= 45u) {
                    uint slot = s_num_rects++;
                    b_boxes.rects[slot] = ivec4(x0, y0, x1, y1);
                    b_boxes.params[slot] = vec4(26.0, 48.0, 2.0, float(k));
                }
            }
        }
        barrier();
    }

    if (tid == 0u) {
        b_boxes.hdr = uvec4(s_num_rects, 0u, 0u, 0u);
    }
}
GLSL3

  # 4. Liquid Glass Optical Refraction, Convex Dome, Inner Tile Bevels & Dispersion Shader (glass_apply.comp)
  # Physics adapted from Kyant0/AndroidLiquidGlass (Backdrop) & styropyr0/Prismal (SDF meniscus + Snell IOR=1.54 + dispersion)
  cat > /tmp/fb_spv/glass_apply.comp << "GLSL4"
#version 450
layout(local_size_x = 16, local_size_y = 16) in;
layout(set = 0, binding = 0, rgba8) readonly uniform image2D u_comp;
layout(set = 0, binding = 1, rgba8) readonly uniform image2D u_ov0;
layout(set = 0, binding = 2, rgba8) readonly uniform image2D u_ov1;
layout(set = 0, binding = 3, rgba8) readonly uniform image2D u_ov2;
layout(set = 0, binding = 4) readonly buffer BoxBuf {
    uvec4 hdr;
    ivec4 rects[8];
    vec4  params[8];
} b_boxes;
layout(set = 0, binding = 5, rgba8) writeonly uniform image2D u_out;
layout(set = 0, binding = 6, rgba8) readonly uniform image2D u_bg;
layout(push_constant) uniform PC {
    ivec2 dims;
    int ov_count;
    int level;
} pc;

float sdRoundedBox(vec2 p, vec2 b, float r) {
    vec2 q = abs(p) - (b - vec2(r));
    return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

bool is_taskbar_carrier(vec4 v) {
    if (v.a < 0.94) return false;
    vec3 dark_rgba  = vec3(17.0 / 255.0, 25.0 / 255.0, 39.0 / 255.0);
    vec3 dark_bgra  = vec3(39.0 / 255.0, 25.0 / 255.0, 17.0 / 255.0);
    vec3 light_rgba = vec3(235.0 / 255.0, 243.0 / 255.0, 1.0);
    vec3 light_bgra = vec3(1.0, 243.0 / 255.0, 235.0 / 255.0);
    vec3 d0 = abs(v.rgb - dark_rgba);
    vec3 d1 = abs(v.rgb - dark_bgra);
    vec3 l0 = abs(v.rgb - light_rgba);
    vec3 l1 = abs(v.rgb - light_bgra);
    float err = min(min(max(d0.r, max(d0.g, d0.b)), max(d1.r, max(d1.g, d1.b))),
                    min(max(l0.r, max(l0.g, l0.b)), max(l1.r, max(l1.g, l1.b))));
    return err <= 0.036;
}

vec4 eval_overlay_stack(ivec2 c) {
    vec3 rgb = vec3(0.0);
    float a = 0.0;
    if (pc.ov_count >= 1) {
        vec4 l0 = imageLoad(u_ov0, c);
        rgb = rgb * (1.0 - l0.a) + l0.rgb;
        a = a + l0.a * (1.0 - a);
    }
    if (pc.ov_count >= 2) {
        vec4 l1 = imageLoad(u_ov1, c);
        rgb = rgb * (1.0 - l1.a) + l1.rgb;
        a = a + l1.a * (1.0 - a);
    }
    if (pc.ov_count >= 3) {
        vec4 l2 = imageLoad(u_ov2, c);
        rgb = rgb * (1.0 - l2.a) + l2.rgb;
        a = a + l2.a * (1.0 - a);
    }
    return vec4(rgb, a);
}

/* Recover unblended live Wallpaper + App Window pixel behind translucent or opaque-carrier glass */
vec3 sample_clean_backdrop(ivec2 raw_c) {
    ivec2 c = clamp(raw_c, ivec2(0), pc.dims - ivec2(1));
    vec4 ov = eval_overlay_stack(c);
    float trans = 1.0 - ov.a;
    if (trans >= 0.42) {
        vec3 comp_rgb = imageLoad(u_comp, c).rgb;
        return clamp((comp_rgb - ov.rgb) / trans, vec3(0.0), vec3(1.0));
    }
    /* Directly beneath an alpha=1.0 Taskbar pill: read the unoccluded live Wallpaper/Window texture u_bg */
    if (is_taskbar_carrier(ov)) {
        return imageLoad(u_bg, c).rgb;
    }
    /* Sample landed beneath a small opaque icon/glyph: probe nearby unoccluded backdrop pixels */
    const ivec2 PROBES[8] = ivec2[8](
        ivec2(8, 0), ivec2(-8, 0), ivec2(0, 8), ivec2(0, -8),
        ivec2(16, 0), ivec2(-16, 0), ivec2(0, 16), ivec2(0, -16)
    );
    vec3 acc = vec3(0.0);
    float wsum = 0.0;
    for (int i = 0; i < 8; i++) {
        ivec2 sc = clamp(c + PROBES[i], ivec2(0), pc.dims - ivec2(1));
        vec4 sov = eval_overlay_stack(sc);
        float st = 1.0 - sov.a;
        if (st >= 0.42) {
            vec3 sc_rgb = clamp((imageLoad(u_comp, sc).rgb - sov.rgb) / st, vec3(0.0), vec3(1.0));
            acc += sc_rgb;
            wsum += 1.0;
        } else if (is_taskbar_carrier(sov)) {
            acc += imageLoad(u_bg, sc).rgb;
            wsum += 1.0;
        }
    }
    if (wsum > 0.0) return acc / wsum;
    return imageLoad(u_bg, c).rgb;
}

/* Crisp 1px optical micro-polish (NOT blur mush!) so refracted background edges stay visibly sharp */
vec3 sample_optical_backdrop(vec2 pos) {
    vec2 fl = floor(pos);
    vec2 fr = pos - fl;
    ivec2 c00 = ivec2(fl);
    vec3 s00 = sample_clean_backdrop(c00);
    vec3 s10 = sample_clean_backdrop(c00 + ivec2(1, 0));
    vec3 s01 = sample_clean_backdrop(c00 + ivec2(0, 1));
    vec3 s11 = sample_clean_backdrop(c00 + ivec2(1, 1));
    vec3 bili = mix(mix(s00, s10, fr.x), mix(s01, s11, fr.x), fr.y);
    vec3 cross_avg = 0.25 * (
        sample_clean_backdrop(c00 + ivec2(2, 0)) +
        sample_clean_backdrop(c00 + ivec2(-1, 0)) +
        sample_clean_backdrop(c00 + ivec2(0, 2)) +
        sample_clean_backdrop(c00 + ivec2(0, -1))
    );
    return mix(bili, cross_avg, 0.28);
}

float glass_alpha_field(ivec2 c) {
    ivec2 cc = clamp(c, ivec2(0), pc.dims - ivec2(1));
    float a = eval_overlay_stack(cc).a;
    /* Clamp out sharp foreground glyphs/icons (a > 0.56) so only translucent QS tile capsules create inner bevels */
    return (a <= 0.56) ? a : 0.22;
}

void main() {
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (p.x >= pc.dims.x || p.y >= pc.dims.y) return;

    vec4 orig_comp = imageLoad(u_comp, p);
    uint n_rects = min(b_boxes.hdr.x, 8u);
    if (n_rects == 0u) {
        imageStore(u_out, p, orig_comp);
        return;
    }

    vec2 pf = vec2(p) + vec2(0.5);
    int hit = -1;
    float hit_dist = 1.0;
    vec2 hit_center = vec2(0.0);
    vec2 hit_half = vec2(1.0);
    float hit_rad = 22.0;
    float hit_bevel = 32.0;
    float hit_kind = 1.0;

    for (uint i = 0u; i < n_rects; i++) {
        ivec4 r = b_boxes.rects[i];
        if (p.x < r.x - 1 || p.x > r.z + 1 || p.y < r.y - 1 || p.y > r.w + 1)
            continue;
        vec2 c = 0.5 * vec2(float(r.x + r.z), float(r.y + r.w));
        vec2 hs = 0.5 * vec2(float(r.z - r.x), float(r.w - r.y));
        float rad = min(b_boxes.params[i].x, min(hs.x, hs.y));
        float d = sdRoundedBox(pf - c, hs, rad);
        if (d <= 0.5) {
            hit = int(i);
            hit_dist = d;
            hit_center = c;
            hit_half = hs;
            hit_rad = rad;
            hit_bevel = max(b_boxes.params[i].y, 14.0);
            hit_kind = b_boxes.params[i].z;
        }
    }

    if (hit < 0) {
        imageStore(u_out, p, orig_comp);
        return;
    }

    /* 1. Outer rounded-box SDF meniscus normal (Kyant0/AndroidLiquidGlass + Prismal dome) */
    vec2 rel = pf - hit_center;
    float dx = sdRoundedBox(rel + vec2(1.0, 0.0), hit_half, hit_rad) -
               sdRoundedBox(rel - vec2(1.0, 0.0), hit_half, hit_rad);
    float dy = sdRoundedBox(rel + vec2(0.0, 1.0), hit_half, hit_rad) -
               sdRoundedBox(rel - vec2(0.0, 1.0), hit_half, hit_rad);
    vec2 grad = (dx * dx + dy * dy > 1e-5) ? normalize(vec2(dx, dy)) : vec2(0.0, -1.0);

    float t = clamp(-hit_dist / hit_bevel, 0.0, 1.0);
    float rim_curve = pow(1.0 - t, 1.65);
    float sin_theta = clamp(rim_curve * 0.93, 0.0, 0.93);

    /* 2. Continuous interior convex magnifying lens + subtle poured-glass liquid wave */
    vec2 rn = rel / max(hit_half, vec2(1.0));
    vec2 convex_lens = rn * (0.24 + 0.16 * dot(rn, rn));
    vec2 liquid_wave = vec2(sin(rel.y * 0.032 + rel.x * 0.014),
                            cos(rel.x * 0.032 - rel.y * 0.014)) * 0.048 * t;

    /* 3. Secondary inner capsule meniscus for Quick Settings tiles & sliders inside Control Center */
    vec2 tile_tilt = vec2(0.0);
    float tile_rim = 0.0;
    if (hit_kind >= 1.5) {
        float ax = glass_alpha_field(p + ivec2(3, 0)) - glass_alpha_field(p - ivec2(3, 0));
        float ay = glass_alpha_field(p + ivec2(0, 3)) - glass_alpha_field(p - ivec2(0, 3));
        vec2 g_tile = vec2(ax, ay);
        float gm = length(g_tile);
        if (gm > 0.018) {
            tile_tilt = -normalize(g_tile) * clamp(gm * 3.4, 0.0, 0.58);
            tile_rim = clamp(gm * 2.2, 0.0, 0.30);
        }
    }

    vec2 xy_slope = grad * sin_theta + convex_lens + liquid_wave + tile_tilt;
    float slope_sq = dot(xy_slope, xy_slope);
    vec3 normal = normalize(vec3(xy_slope, sqrt(max(1.0 - min(slope_sq, 0.88), 0.12))));

    /* Physical Snell law refraction (high-dispersion flint/crown liquid crystal IOR = 1.54) */
    float lens_depth = (pc.level == 1) ? 34.0 : ((pc.level == 3) ? 76.0 : 54.0);
    vec3 refr = refract(vec3(0.0, 0.0, -1.0), normal, 1.0 / 1.54);
    vec2 disp = refr.xy * lens_depth;

    /* 3-channel RGB prismatic chromatic dispersion */
    float col_r = sample_optical_backdrop(pf + disp * 0.80).r;
    float col_g = sample_optical_backdrop(pf + disp * 1.00).g;
    float col_b = sample_optical_backdrop(pf + disp * 1.22).b;
    vec3 refr_rgb = vec3(col_r, col_g, col_b);

    /* 1.30x vibrancy saturation boost */
    float luma = dot(refr_rgb, vec3(0.2126, 0.7152, 0.0722));
    vec3 vibrant = clamp(mix(vec3(luma), refr_rgb, 1.30), vec3(0.0), vec3(1.0));

    /* Dual Blinn-Phong + Fresnel directional rim sheen + crisp 1.8px crystal border */
    float fresnel = pow(1.0 - normal.z, 2.8) * 0.30;
    float spec_tl = pow(max(dot(normal.xy, normalize(vec2(-0.58, -0.81))), 0.0), 3.5) * (1.0 - t) * 0.50;
    float spec_br = pow(max(dot(normal.xy, normalize(vec2(0.58, 0.81))), 0.0), 4.5) * (1.0 - t) * 0.24;
    float crisp_rim = smoothstep(-2.4, -0.2, hit_dist) * 0.32;
    vec3 glass_backdrop = clamp(
        vibrant + vec3(fresnel + spec_tl + crisp_rim + tile_rim * 0.65) + vec3(0.76, 0.88, 1.0) * (spec_br + tile_rim * 0.35),
        vec3(0.0), vec3(1.0)
    );

    /* Re-composite foreground UI:
     * - Opaque-forced Taskbar background carrier (#111927 / #EBF3FF) becomes 84% refracted live crystal + 16% glass veil
     * - App icons, Google-gradient "F" icon, QS icons, sliders & text remain 100% razor-sharp! */
    vec4 ov_here = eval_overlay_stack(p);
    vec3 final_rgb;
    if (hit_kind < 1.5 && is_taskbar_carrier(ov_here)) {
        final_rgb = mix(glass_backdrop, ov_here.rgb, 0.16);
    } else {
        final_rgb = glass_backdrop * (1.0 - ov_here.a) + ov_here.rgb;
    }

    float edge_aa = clamp(0.5 - hit_dist, 0.0, 1.0);
    vec3 blended = mix(orig_comp.rgb, final_rgb, edge_aa);
    imageStore(u_out, p, vec4(blended, orig_comp.a));
}
GLSL4

  glslangValidator -V --vn fidebook_mblur_est_spv /tmp/fb_spv/est.comp -o /tmp/fb_spv/est.h >/dev/null
  glslangValidator -V --vn fidebook_mblur_apply_spv /tmp/fb_spv/apply.comp -o /tmp/fb_spv/apply.h >/dev/null
  glslangValidator -V --vn fidebook_glass_detect_spv /tmp/fb_spv/glass_detect.comp -o /tmp/fb_spv/glass_det.h >/dev/null
  glslangValidator -V --vn fidebook_glass_apply_spv /tmp/fb_spv/glass_apply.comp -o /tmp/fb_spv/glass_app.h >/dev/null
  cat /tmp/fb_spv/est.h /tmp/fb_spv/apply.h /tmp/fb_spv/glass_det.h /tmp/fb_spv/glass_app.h > src/amd/vulkan/fidebook_mblur_spirv.h
  cp /h/fidebook_mblur.h src/amd/vulkan/fidebook_mblur.h
  cp /h/fidebook_liquid_glass.h src/amd/vulkan/fidebook_liquid_glass.h
  python3 /h/patch_mesa.py
  BUILD_KEY="$MESA_TAG-$DRM_TAG-fidebook-1.25"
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
