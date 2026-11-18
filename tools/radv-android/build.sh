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

void main() {
    uint tid = gl_LocalInvocationID.x;
    int gw = min((pc.dims.x + 3) / 4, 1024);
    int gh = (pc.dims.y + 3) / 4;
    int dock_split_y = max(pc.dims.y - 136, pc.dims.y * 3 / 4);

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

        uint total_cells = uint(gw * gh);
        for (uint idx = tid; idx < total_cells; idx += 256u) {
            int gx = int(idx % uint(gw));
            int gy = int(idx / uint(gw));
            ivec2 px = ivec2(min(gx * 4 + 1, pc.dims.x - 1), min(gy * 4 + 1, pc.dims.y - 1));
            vec4 v = load_ov(k, px);
            /* Liquid Glass carrier alpha window: 0.115..0.465 (ignores 0.07 scrims & 1.0 opaque icons) */
            if (v.a >= 0.115 && v.a <= 0.465) {
                if (px.y >= dock_split_y) {
                    atomicMin(s_dock_x0, uint(gx * 4));
                    atomicMax(s_dock_x1, uint(min(gx * 4 + 4, pc.dims.x)));
                    atomicMin(s_dock_y0, uint(gy * 4));
                    atomicMax(s_dock_y1, uint(min(gy * 4 + 4, pc.dims.y)));
                    atomicAdd(s_dock_hits, 1u);
                } else if (px.y >= 24) {
                    atomicAdd(s_col_hits[gx], 1u);
                    atomicMin(s_col_y0[gx], uint(gy * 4));
                    atomicMax(s_col_y1[gx], uint(min(gy * 4 + 4, dock_split_y)));
                }
            }
        }
        barrier();

        if (tid == 0u) {
            /* 1. Taskbar / Dock capsule or bar */
            if (s_dock_hits >= 14u && s_dock_x1 > s_dock_x0 + 110u && s_dock_y1 > s_dock_y0 + 26u && s_num_rects < 8u) {
                int x0 = int(s_dock_x0);
                int y0 = int(s_dock_y0);
                int x1 = int(s_dock_x1);
                int y1 = int(s_dock_y1);
                float h_box = float(y1 - y0);
                float rad = (x1 - x0 >= pc.dims.x - 16) ? 18.0 : min(24.0, h_box * 0.48);
                float bev = min(24.0, h_box * 0.45);
                uint slot = s_num_rects++;
                b_boxes.rects[slot] = ivec4(x0, y0, x1, y1);
                b_boxes.params[slot] = vec4(rad, bev, 1.0, float(k));
            }

            /* 2. Upper panels: Control Center (Quick Settings), Notification Shade, and App Menu */
            int c = 0;
            while (c < gw && s_num_rects < 8u) {
                if (s_col_hits[c] < 5u) {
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
                    if (s_col_hits[c] >= 5u) {
                        c_end = c;
                        min_y = min(min_y, s_col_y0[c]);
                        max_y = max(max_y, s_col_y1[c]);
                        sum_hits += s_col_hits[c];
                        c++;
                    } else {
                        /* Bridge small internal gaps <= 4 grid cols (16px) inside tile grids */
                        int look = 1;
                        bool bridge = false;
                        while (look <= 4 && (c + look) < gw) {
                            if (s_col_hits[c + look] >= 5u) {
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
                if ((x1 - x0) >= 180 && (y1 - y0) >= 110 && sum_hits >= 60u) {
                    uint slot = s_num_rects++;
                    b_boxes.rects[slot] = ivec4(x0, y0, x1, y1);
                    b_boxes.params[slot] = vec4(26.0, 30.0, 2.0, float(k));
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

  # 4. Liquid Glass Optical Refraction & Dispersion Shader (glass_apply.comp)
  # Physics adapted from Kyant0/AndroidLiquidGlass (Backdrop) & styropyr0/Prismal (SDF meniscus + Snell IOR=1.52 + dispersion)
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
layout(push_constant) uniform PC {
    ivec2 dims;
    int ov_count;
    int level;
} pc;

float sdRoundedBox(vec2 p, vec2 b, float r) {
    vec2 q = abs(p) - (b - vec2(r));
    return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;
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

/* Recover unblended live Wallpaper + App Window pixel behind translucent overlays */
vec3 sample_clean_backdrop(ivec2 raw_c) {
    ivec2 c = clamp(raw_c, ivec2(0), pc.dims - ivec2(1));
    vec4 ov = eval_overlay_stack(c);
    float trans = 1.0 - ov.a;
    if (trans >= 0.44) {
        vec3 comp_rgb = imageLoad(u_comp, c).rgb;
        return clamp((comp_rgb - ov.rgb) / trans, vec3(0.0), vec3(1.0));
    }
    /* Sample landed beneath an opaque icon/glyph: probe nearby unoccluded backdrop pixels */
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
        if (st >= 0.44) {
            vec3 sc_rgb = clamp((imageLoad(u_comp, sc).rgb - sov.rgb) / st, vec3(0.0), vec3(1.0));
            acc += sc_rgb;
            wsum += 1.0;
        }
    }
    if (wsum > 0.0) return acc / wsum;
    return imageLoad(u_comp, c).rgb;
}

vec3 sample_frosted_backdrop(vec2 pos) {
    ivec2 c = ivec2(round(pos));
    vec3 s0 = sample_clean_backdrop(c) * 0.40;
    vec3 s1 = sample_clean_backdrop(c + ivec2(2, 0)) * 0.15;
    vec3 s2 = sample_clean_backdrop(c + ivec2(-2, 0)) * 0.15;
    vec3 s3 = sample_clean_backdrop(c + ivec2(0, 2)) * 0.15;
    vec3 s4 = sample_clean_backdrop(c + ivec2(0, -2)) * 0.15;
    return s0 + s1 + s2 + s3 + s4;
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
    float hit_rad = 20.0;
    float hit_bevel = 24.0;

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
            hit_bevel = max(b_boxes.params[i].y, 8.0);
        }
    }

    if (hit < 0) {
        imageStore(u_out, p, orig_comp);
        return;
    }

    /* Analytical SDF gradient + Prismal circular-arc meniscus dome normal */
    vec2 rel = pf - hit_center;
    float dx = sdRoundedBox(rel + vec2(1.0, 0.0), hit_half, hit_rad) -
               sdRoundedBox(rel - vec2(1.0, 0.0), hit_half, hit_rad);
    float dy = sdRoundedBox(rel + vec2(0.0, 1.0), hit_half, hit_rad) -
               sdRoundedBox(rel - vec2(0.0, 1.0), hit_half, hit_rad);
    vec2 grad = (dx * dx + dy * dy > 1e-5) ? normalize(vec2(dx, dy)) : vec2(0.0, -1.0);

    float t = clamp(-hit_dist / hit_bevel, 0.0, 1.0);
    float rim_curve = (1.0 - t) * (1.0 - t);
    float sin_theta = clamp(rim_curve * 0.90, 0.0, 0.90);
    float cos_theta = sqrt(max(1.0 - sin_theta * sin_theta, 0.12));

    /* Gentle convex macro-dome across panel interior so background gently bends across whole glass surface */
    vec2 macro_tilt = (rel / max(hit_half, vec2(1.0))) * 0.12;
    vec3 normal = normalize(vec3(grad * sin_theta + macro_tilt, cos_theta));

    /* Physical Snell law refraction (crown glass IOR = 1.52) + Settings level scaling */
    float lens_depth = (pc.level == 1) ? 18.0 : ((pc.level == 3) ? 44.0 : 30.0);
    vec3 refr = refract(vec3(0.0, 0.0, -1.0), normal, 1.0 / 1.52);
    vec2 disp = refr.xy * lens_depth;

    /* 3-channel RGB prismatic chromatic dispersion (Kyant0/AndroidLiquidGlass) */
    float col_r = sample_frosted_backdrop(pf + disp * 0.82).r;
    float col_g = sample_frosted_backdrop(pf + disp * 1.00).g;
    float col_b = sample_frosted_backdrop(pf + disp * 1.18).b;
    vec3 refr_rgb = vec3(col_r, col_g, col_b);

    /* 1.26x vibrancy saturation boost so refracted colors stay luminous through frosted crystal */
    float luma = dot(refr_rgb, vec3(0.2126, 0.7152, 0.0722));
    vec3 vibrant = clamp(mix(vec3(luma), refr_rgb, 1.26), vec3(0.0), vec3(1.0));

    /* Dual Blinn-Phong + Fresnel directional rim highlights (styropyr0/Prismal) */
    float fresnel = pow(1.0 - normal.z, 3.0) * 0.25;
    float spec_tl = pow(max(dot(normal.xy, normalize(vec2(-0.55, -0.83))), 0.0), 4.0) * (1.0 - t) * 0.42;
    float spec_br = pow(max(dot(normal.xy, normalize(vec2(0.55, 0.83))), 0.0), 5.0) * (1.0 - t) * 0.18;
    vec3 glass_backdrop = clamp(vibrant + vec3(fresnel + spec_tl) + vec3(0.76, 0.87, 1.0) * spec_br,
                                vec3(0.0), vec3(1.0));

    /* Re-composite unwarped foreground UI (Taskbar "F" icon, app icons, Control Center sliders & text) */
    vec4 ov_here = eval_overlay_stack(p);
    vec3 final_rgb = glass_backdrop * (1.0 - ov_here.a) + ov_here.rgb;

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
