#ifndef FIDEBOOK_GLASS_COMMON_GLSL
#define FIDEBOOK_GLASS_COMMON_GLSL

// Shared with the driver's C push constants: exactly 32 bytes, including reserved.
// Explicit offsets and build_shaders.sh SPIR-V reflection prevent ABI drift.
layout(push_constant, std430) uniform PC {
    layout(offset = 0) ivec2 dims;
    layout(offset = 8) int ov_count;
    layout(offset = 12) int level;
    layout(offset = 16) int bg_valid;
    layout(offset = 20) int bg_swizzle;
    layout(offset = 24) int blur_px;
    layout(offset = 28) int reserved;
} pc;

#include "glass_carrier.glsl"

bool is_taskbar_carrier(vec4 v) {
    return matches_taskbar_carrier(v, 0.036);
}

#endif
