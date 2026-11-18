#!/usr/bin/env python3
"""Generate FideBookOS visual branding assets, 60 FPS motion-blur bootanimation.zip,
embedded C RGBA logo header for the graphical installer, and signed Android RRO
overlay APKs (replacing the Dock Google "G" and Settings icons with the Google-gradient "F").

Note: Uses a transient ephemeral signing key in /tmp during APK packaging so no private keys
are ever stored in the repository.
"""
import base64
import hashlib
import io
import math
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path
from PIL import Image, ImageChops, ImageDraw, ImageEnhance, ImageFilter, ImageFont

REPO = Path(__file__).resolve().parent.parent
OUT_DIR = REPO / "usb" / "branding"
OVERLAY_DIR = OUT_DIR / "overlays"

SRC_LOGO_CANDIDATES = [
    Path("/home/jaydenokougha/.gemini/antigravity/brain/755bd9e2-d5fe-48cb-85f7-c04888a1bf1b/fidebookos_google_f_logo_1794969857724.jpg"),
    OUT_DIR / "fidebookos-logo-source.png",
]
SRC_WALL_CANDIDATES = [
    Path("/home/jaydenokougha/.gemini/antigravity/brain/755bd9e2-d5fe-48cb-85f7-c04888a1bf1b/fidebookos_google_wallpaper_1794969866037.jpg"),
    OUT_DIR / "wallpaper.jpg",
]


def load_or_draw_google_f(size=512):
    """Extract clean transparent RGBA Google-gradient 'F' icon from generated artwork
    (or render high-precision vector fallback if building on another machine)."""
    src_img = None
    for p in SRC_LOGO_CANDIDATES:
        if p.exists():
            src_img = Image.open(p).convert("RGB")
            break

    if src_img is not None:
        # Save clean lossless source copy inside usb/branding so future rebuilds are self-contained
        OUT_DIR.mkdir(parents=True, exist_ok=True)
        if p != OUT_DIR / "fidebookos-logo-source.png":
            src_img.resize((512, 512), Image.Resampling.LANCZOS).save(OUT_DIR / "fidebookos-logo-source.png")
        im = src_img.resize((size * 2, size * 2), Image.Resampling.LANCZOS)
        px = im.load()
        w, h = im.size
        # Sample corner obsidian background color (~#07090F)
        bg_r, bg_g, bg_b = px[8, 8]
        alpha = Image.new("L", (w, h), 0)
        apx = alpha.load()
        rgb_out = Image.new("RGB", (w, h), (0, 0, 0))
        opx = rgb_out.load()
        for y in range(h):
            for x in range(w):
                r, g, b = px[x, y]
                dist = max(abs(r - bg_r), abs(g - bg_g), abs(b - bg_b))
                if dist <= 18:
                    a = 0
                elif dist >= 46:
                    a = 255
                else:
                    a = int((dist - 18) * 255 / 28)
                apx[x, y] = a
                if a > 0:
                    # Unpremultiply dark fringe for crisp anti-aliased edge on any taskbar background
                    scale = 255.0 / max(a, 64)
                    nr = min(255, max(0, int((r - bg_r * (1.0 - a / 255.0)) * min(scale, 1.35))))
                    ng = min(255, max(0, int((g - bg_g * (1.0 - a / 255.0)) * min(scale, 1.35))))
                    nb = min(255, max(0, int((b - bg_b * (1.0 - a / 255.0)) * min(scale, 1.35))))
                    opx[x, y] = (nr, ng, nb)
        alpha = alpha.filter(ImageFilter.GaussianBlur(radius=1.0))
        rgba = Image.merge("RGBA", (*rgb_out.split(), alpha))
        # Crop tight to bounding box and center cleanly with 10% breathing margin
        bbox = rgba.getbbox()
        if bbox:
            cropped = rgba.crop(bbox)
            cw, ch = cropped.size
            target_h = int(size * 0.82)
            target_w = max(1, int(cw * (target_h / ch)))
            cropped = cropped.resize((target_w, target_h), Image.Resampling.LANCZOS)
            canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
            canvas.paste(cropped, ((size - target_w) // 2, (size - target_h) // 2), cropped)
            return canvas

    # Procedural supersampled Google-gradient rounded "F" fallback
    ss = size * 4
    mask = Image.new("L", (ss, ss), 0)
    md = ImageDraw.Draw(mask)
    rx0, ry0 = int(ss * 0.25), int(ss * 0.14)
    stem_w = int(ss * 0.17)
    bar_h = int(ss * 0.16)
    rad = int(ss * 0.06)
    md.rounded_rectangle([rx0, ry0, rx0 + stem_w, int(ss * 0.86)], radius=rad, fill=255)
    md.rounded_rectangle([rx0, ry0, int(ss * 0.77), ry0 + bar_h], radius=rad, fill=255)
    mid_y = int(ss * 0.45)
    md.rounded_rectangle([rx0, mid_y, int(ss * 0.68), mid_y + bar_h], radius=rad, fill=255)
    grad = Image.new("RGB", (ss, ss))
    gd = ImageDraw.Draw(grad)
    # 4-corner Google colors blurred into smooth mesh
    gd.rectangle([0, 0, ss // 2, ss // 2], fill=(66, 133, 244))
    gd.rectangle([ss // 2, 0, ss, ss // 2], fill=(234, 67, 53))
    gd.rectangle([ss // 2, ss // 2, ss, ss], fill=(251, 188, 5))
    gd.rectangle([0, ss // 2, ss // 2, ss], fill=(52, 168, 83))
    grad = grad.filter(ImageFilter.GaussianBlur(radius=ss * 0.18))
    out = Image.merge("RGBA", (*grad.split(), mask))
    return out.resize((size, size), Image.Resampling.LANCZOS)


def pick_font(size, bold=False):
    candidates = [
        "/usr/share/fonts/google-noto/NotoSans-SemiBold.ttf" if bold else "/usr/share/fonts/google-noto/NotoSans-Regular.ttf",
        "/usr/share/fonts/google-noto/NotoSans-Bold.ttf",
        "/usr/share/fonts/google-noto/NotoSans-Medium.ttf",
        "/usr/share/fonts/google-noto/NotoSans-Regular.ttf",
        "/usr/share/fonts/abattis-cantarell-fonts/Cantarell-VF.otf",
    ]
    for c in candidates:
        if os.path.exists(c):
            return ImageFont.truetype(c, size)
    return ImageFont.load_default()


def directional_motion_blur(img, dx, dy, samples=9):
    """Apply smooth directional velocity motion blur along vector (dx, dy)."""
    if abs(dx) < 0.8 and abs(dy) < 0.8:
        return img
    acc = None
    weight_sum = 0.0
    for i in range(samples):
        t = (i / (samples - 1)) - 0.5
        ox = int(round(dx * t))
        oy = int(round(dy * t))
        shifted = ImageChops.offset(img, ox, oy)
        # Clear wrap-around edges
        d = ImageDraw.Draw(shifted)
        w, h = shifted.size
        if ox > 0:
            d.rectangle([0, 0, ox, h], fill=(0, 0, 0, 0))
        elif ox < 0:
            d.rectangle([w + ox, 0, w, h], fill=(0, 0, 0, 0))
        if oy > 0:
            d.rectangle([0, 0, w, oy], fill=(0, 0, 0, 0))
        elif oy < 0:
            d.rectangle([0, h + oy, w, h], fill=(0, 0, 0, 0))
        w_i = 1.0 - 0.55 * abs(t * 2.0)
        if acc is None:
            acc = shifted.copy()
            weight_sum = w_i
        else:
            alpha = w_i / (weight_sum + w_i)
            acc = Image.blend(acc, shifted, alpha)
            weight_sum += w_i
    return acc


def build_bootanimation(logo_rgba, out_zip):
    """Render 1920x1080 @ 60 FPS motion-blur bootanimation.zip (STORE uncompressed)."""
    W, H = 1920, 1080
    BG = (7, 9, 15)
    logo_sz = 236
    logo = logo_rgba.resize((logo_sz, logo_sz), Image.Resampling.LANCZOS)

    # Pre-render soft Google multi-color ambient aura behind the "F"
    aura_base = logo.resize((360, 360), Image.Resampling.BILINEAR).filter(ImageFilter.GaussianBlur(radius=52))

    # Pre-render crisp "FideBookOS" wordmark layer
    font_brand = pick_font(54, bold=True)
    word_layer = Image.new("RGBA", (640, 96), (0, 0, 0, 0))
    wd = ImageDraw.Draw(word_layer)
    txt = "FideBookOS"
    tb = wd.textbbox((0, 0), txt, font=font_brand)
    tw, th = tb[2] - tb[0], tb[3] - tb[1]
    tx = (640 - tw) // 2
    ty = (96 - th) // 2 - tb[1]
    # Crisp porcelain white "FideBook" + subtle Google-blue tint on "OS"
    prefix = "FideBook"
    suffix = "OS"
    pb = wd.textbbox((0, 0), prefix, font=font_brand)
    pw = pb[2] - pb[0]
    wd.text((tx, ty), prefix, font=font_brand, fill=(244, 247, 255, 255))
    wd.text((tx + pw + 2, ty), suffix, font=font_brand, fill=(108, 168, 255, 255))

    cx, cy = W // 2, H // 2 - 42
    word_y = cy + logo_sz // 2 + 28

    streaks = [
        ((-520, -240), (66, 133, 244)),   # Google Blue
        ((520, -220),  (234, 67, 53)),    # Google Red
        ((480, 220),   (251, 188, 5)),    # Google Yellow
        ((-480, 240),  (52, 168, 83)),    # Google Green
    ]

    frames_part0 = []
    N0 = 60  # 1.0s @ 60fps
    for i in range(N0):
        u = i / (N0 - 1)
        frame = Image.new("RGB", (W, H), BG)

        # 1. Motion-blurred Google color streaks converging (u in 0..0.62)
        if u < 0.68:
            su = min(1.0, u / 0.56)
            ease = 1.0 - pow(1.0 - su, 3.2)
            vel = max(0.0, (1.0 - su) * 95.0)
            streak_layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
            sd = ImageDraw.Draw(streak_layer)
            fade = int(235 * math.sin(min(1.0, u / 0.68) * math.pi))
            for (sx, sy), col in streaks:
                px_pos = int(cx + sx * (1.0 - ease))
                py_pos = int(cy + sy * (1.0 - ease))
                r = int(38 - 14 * ease)
                sd.ellipse([px_pos - r, py_pos - r, px_pos + r, py_pos + r], fill=(*col, fade))
            streak_layer = streak_layer.filter(ImageFilter.GaussianBlur(radius=14))
            streak_layer = directional_motion_blur(streak_layer, vel, vel * 0.42, samples=7)
            frame.paste(streak_layer, (0, 0), streak_layer)

        # 2. Logo materializing with spring scale + directional motion blur damping
        if u >= 0.22:
            lu = min(1.0, (u - 0.22) / 0.58)
            spring = 1.0 - math.exp(-5.5 * lu) * math.cos(5.2 * lu)
            sc = max(0.25, min(1.12, 0.55 + 0.45 * spring))
            lw = int(logo_sz * sc)
            lh = int(logo_sz * sc)
            cur_logo = logo.resize((lw, lh), Image.Resampling.LANCZOS)
            l_alpha = min(1.0, (u - 0.22) / 0.28)
            if l_alpha < 1.0:
                a = cur_logo.getchannel("A").point(lambda v, f=l_alpha: int(v * f))
                cur_logo.putalpha(a)
            blur_amt = max(0.0, (1.0 - lu) * 44.0)
            if blur_amt > 1.5:
                pad = 80
                tmp = Image.new("RGBA", (lw + pad * 2, lh + pad * 2), (0, 0, 0, 0))
                tmp.paste(cur_logo, (pad, pad), cur_logo)
                tmp = directional_motion_blur(tmp, blur_amt, 0.0, samples=7)
                frame.paste(tmp, (cx - lw // 2 - pad, cy - lh // 2 - pad), tmp)
            else:
                # Aura glow
                aura_op = min(0.58, lu * 0.58)
                aura_cur = aura_base.copy()
                aura_cur.putalpha(aura_cur.getchannel("A").point(lambda v, f=aura_op: int(v * f)))
                frame.paste(aura_cur, (cx - 180, cy - 180), aura_cur)
                frame.paste(cur_logo, (cx - lw // 2, cy - lh // 2), cur_logo)

        # 3. Wordmark "FideBookOS" sliding in with horizontal motion blur
        if u >= 0.42:
            wu = min(1.0, (u - 0.42) / 0.52)
            wease = 1.0 - pow(1.0 - wu, 3.0)
            wx_off = int((1.0 - wease) * 76)
            wblur = (1.0 - wease) * 42.0
            wl = word_layer.copy()
            wl.putalpha(wl.getchannel("A").point(lambda v, f=wease: int(v * f)))
            if wblur > 1.2:
                wl = directional_motion_blur(wl, wblur, 0.0, samples=7)
            frame.paste(wl, (cx - 320 + wx_off, word_y), wl)

        buf = io.BytesIO()
        frame.save(buf, format="PNG", compress_level=1)
        frames_part0.append(buf.getvalue())

    # Part 1: 60-frame seamless 60 FPS breathing aura + shimmer loop
    frames_part1 = []
    N1 = 60
    for i in range(N1):
        phase = (2.0 * math.pi * i) / N1
        frame = Image.new("RGB", (W, H), BG)
        aura_op = 0.50 + 0.16 * math.sin(phase)
        aura_cur = aura_base.copy()
        aura_cur.putalpha(aura_cur.getchannel("A").point(lambda v, f=aura_op: int(v * f)))
        frame.paste(aura_cur, (cx - 180, cy - 180), aura_cur)
        frame.paste(logo, (cx - logo_sz // 2, cy - logo_sz // 2), logo)
        frame.paste(word_layer, (cx - 320, word_y), word_layer)

        # Subtle 4-color Google loading pill bar beneath wordmark with motion-blurred comet
        bar_w, bar_h = 180, 4
        bx0 = cx - bar_w // 2
        by0 = word_y + 84
        pill = Image.new("RGBA", (bar_w + 80, 32), (0, 0, 0, 0))
        pd = ImageDraw.Draw(pill)
        pd.rounded_rectangle([40, 14, 40 + bar_w, 14 + bar_h], radius=2, fill=(38, 46, 68, 220))
        comet_x = 40 + int((bar_w - 48) * (0.5 + 0.5 * math.sin(phase)))
        cols = [(66, 133, 244), (234, 67, 53), (251, 188, 5), (52, 168, 83)]
        cidx = (i * 4 // N1) % 4
        ncidx = (cidx + 1) % 4
        frac = ((i * 4) % N1) / N1
        cc = tuple(int(cols[cidx][k] * (1 - frac) + cols[ncidx][k] * frac) for k in range(3))
        comet = Image.new("RGBA", (bar_w + 80, 32), (0, 0, 0, 0))
        cd = ImageDraw.Draw(comet)
        cd.rounded_rectangle([comet_x, 13, comet_x + 48, 19], radius=3, fill=(*cc, 255))
        vel_x = math.cos(phase) * 24.0
        comet = directional_motion_blur(comet, vel_x, 0.0, samples=7)
        pill = Image.alpha_composite(pill, comet)
        frame.paste(pill, (bx0 - 40, by0 - 14), pill)

        buf = io.BytesIO()
        frame.save(buf, format="PNG", compress_level=1)
        frames_part1.append(buf.getvalue())

    with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_STORED) as zf:
        zf.writestr("desc.txt", "1920 1080 60\np 1 0 part0\np 0 0 part1\n")
        for idx, data in enumerate(frames_part0):
            zf.writestr(f"part0/{idx:04d}.png", data)
        for idx, data in enumerate(frames_part1):
            zf.writestr(f"part1/{idx:04d}.png", data)


def write_c_logo_header(logo_rgba, out_h):
    """Export 72x72 premultiplied-ready RGBA array for the static graphical installer (fidebook-gui)."""
    im = logo_rgba.resize((72, 72), Image.Resampling.LANCZOS)
    raw = im.tobytes()
    lines = [
        "/* Auto-generated by tools/build_fidebook_branding.py: 72x72 RGBA Google-gradient 'F' emblem */",
        "#ifndef FIDEBOOK_LOGO_RGBA_H",
        "#define FIDEBOOK_LOGO_RGBA_H",
        "#include <stdint.h>",
        "#define FIDEBOOK_LOGO_W 72",
        "#define FIDEBOOK_LOGO_H 72",
        "static const uint8_t fidebook_logo_rgba[72 * 72 * 4] = {",
    ]
    for i in range(0, len(raw), 24):
        chunk = ", ".join(f"0x{b:02x}" for b in raw[i:i + 24])
        lines.append(f"    {chunk},")
    lines += ["};", "#endif"]
    out_h.write_text("\n".join(lines) + "\n")


# ---------------------------------------------------------------------------
# Binary AXML + resources.arsc + APK Signature Scheme v2/v1 RRO Builder
# ---------------------------------------------------------------------------

def encode_utf16_string_pool(strings):
    """Build a valid Android ResStringPool (UTF-16LE, RES_STRING_POOL_TYPE = 0x0001)."""
    blobs = []
    offsets = []
    cur = 0
    for s in strings:
        u16 = s.encode("utf-16le")
        char_len = len(s)
        b = struct.pack("<H", char_len) + u16 + b"\x00\x00"
        offsets.append(cur)
        blobs.append(b)
        cur += len(b)
    str_data = b"".join(blobs)
    while len(str_data) % 4 != 0:
        str_data += b"\x00"
    hdr_size = 28
    strings_start = hdr_size + 4 * len(strings)
    total_size = strings_start + len(str_data)
    hdr = struct.pack(
        "<HHIIIIII",
        0x0001,        # RES_STRING_POOL_TYPE
        hdr_size,
        total_size,
        len(strings),
        0,             # styleCount
        0,             # flags (UTF-16)
        strings_start,
        0,             # stylesStart
    )
    return hdr + b"".join(struct.pack("<I", o) for o in offsets) + str_data


def build_rro_manifest_axml(package_name, target_package, label, priority=9999):
    """Build binary AndroidManifest.xml for a static high-priority RRO overlay."""
    ANDROID_NS = "http://schemas.android.com/apk/res/android"
    # Android resource IDs for manifest attributes MUST sit at exact indices in the ResXMLResourceMap
    attr_defs = [
        ("label", 0x01010001),
        ("hasCode", 0x0101000c),
        ("priority", 0x0101001c),
        ("targetPackage", 0x01010021),
        ("minSdkVersion", 0x0101020c),
        ("versionCode", 0x0101021b),
        ("versionName", 0x0101021c),
        ("targetSdkVersion", 0x01010270),
        ("isStatic", 0x010104ae),
    ]
    strings = [name for name, _ in attr_defs] + [
        ANDROID_NS,
        "android",
        "manifest",
        "package",
        package_name,
        "1.0",
        "uses-sdk",
        "overlay",
        "application",
        label,
        target_package,
    ]
    idx = {s: i for i, s in enumerate(strings)}
    spool = encode_utf16_string_pool(strings)

    res_ids = [rid for _, rid in attr_defs]
    res_map = struct.pack("<HHI", 0x0180, 8, 8 + 4 * len(res_ids)) + b"".join(
        struct.pack("<I", r) for r in res_ids
    )

    def ns_start(prefix, uri, line=1):
        return struct.pack("<HHIIII", 0x0100, 16, 24, line, 0xFFFFFFFF, idx[prefix]) + struct.pack("<I", idx[uri])

    def ns_end(prefix, uri, line=1):
        return struct.pack("<HHIIII", 0x0101, 16, 24, line, 0xFFFFFFFF, idx[prefix]) + struct.pack("<I", idx[uri])

    def start_elem(name, attrs, line=1):
        # attrs: list of (ns_str_or_None, name_str, raw_str_or_None, dtype, dval)
        # Android requires attributes sorted by resource ID first, then unmapped attributes!
        body = b""
        for ans, aname, raw, dtype, dval in attrs:
            ns_i = idx[ans] if ans is not None else -1
            nm_i = idx[aname]
            rw_i = idx[raw] if raw is not None else -1
            body += struct.pack("<iiiHBBI", ns_i, nm_i, rw_i, 8, 0, dtype, dval & 0xFFFFFFFF)
        total = 36 + len(body)
        hdr = struct.pack(
            "<HHIIIiiHHHHHH",
            0x0102, 16, total, line, 0xFFFFFFFF,
            -1, idx[name], 0x14, 0x14, len(attrs), 0, 0, 0,
        )
        return hdr + body

    def end_elem(name, line=1):
        return struct.pack("<HHIIIii", 0x0103, 16, 24, line, 0xFFFFFFFF, -1, idx[name])

    TYPE_STRING = 0x03
    TYPE_INT_DEC = 0x10
    TYPE_BOOL = 0x12

    chunks = [
        spool,
        res_map,
        ns_start("android", ANDROID_NS, 2),
        start_elem(
            "manifest",
            [
                (ANDROID_NS, "versionCode", None, TYPE_INT_DEC, 100),
                (ANDROID_NS, "versionName", "1.0", TYPE_STRING, idx["1.0"]),
                (None, "package", package_name, TYPE_STRING, idx[package_name]),
            ],
            2,
        ),
        start_elem(
            "uses-sdk",
            [
                (ANDROID_NS, "minSdkVersion", None, TYPE_INT_DEC, 34),
                (ANDROID_NS, "targetSdkVersion", None, TYPE_INT_DEC, 37),
            ],
            3,
        ),
        end_elem("uses-sdk", 3),
        start_elem(
            "overlay",
            [
                (ANDROID_NS, "priority", None, TYPE_INT_DEC, priority),
                (ANDROID_NS, "targetPackage", target_package, TYPE_STRING, idx[target_package]),
                (ANDROID_NS, "isStatic", None, TYPE_BOOL, 0xFFFFFFFF),
            ],
            4,
        ),
        end_elem("overlay", 4),
        start_elem(
            "application",
            [
                (ANDROID_NS, "label", label, TYPE_STRING, idx[label]),
                (ANDROID_NS, "hasCode", None, TYPE_BOOL, 0),
            ],
            5,
        ),
        end_elem("application", 5),
        end_elem("manifest", 6),
        ns_end("android", ANDROID_NS, 6),
    ]
    payload = b"".join(chunks)
    return struct.pack("<HHI", 0x0003, 8, 8 + len(payload)) + payload


def build_resources_arsc(package_name, drawable_entries):
    """Build uncompressed ResTable (resources.arsc) mapping drawable names -> PNG file paths in APK."""
    global_strings = [path for _, path in drawable_entries]
    g_pool = encode_utf16_string_pool(global_strings)
    type_pool = encode_utf16_string_pool(["drawable"])
    key_pool = encode_utf16_string_pool([name for name, _ in drawable_entries])

    n = len(drawable_entries)
    # ResTable_typeSpec (0x0202): header 16 bytes + n * uint32 flags (CONFIG_DENSITY = 0x0100)
    typespec = struct.pack("<HHIBBH", 0x0202, 16, 16 + 4 * n, 1, 0, 0) + struct.pack("<I", n) + (
        struct.pack("<I", 0x0100) * n
    )

    # ResTable_config (size = 64 bytes): density = 480 (xxhdpi), sdkVersion = 4
    cfg = bytearray(64)
    struct.pack_into("<I", cfg, 0, 64)       # size
    struct.pack_into("<H", cfg, 10, 480)     # density = 480 (xxhdpi)
    struct.pack_into("<H", cfg, 16, 4)       # sdkVersion = 4

    # ResTable_type (0x0201): header = 20 + 64 = 84 bytes, followed by n * uint32 entry offsets, then entries
    type_hdr_sz = 20 + len(cfg)
    entries_start = type_hdr_sz + 4 * n
    entry_blobs = []
    entry_offsets = []
    cur = 0
    for i in range(n):
        entry_offsets.append(cur)
        # ResTable_entry (8 bytes: size=8, flags=0, key=i) + Res_value (8 bytes: size=8, res0=0, dataType=TYPE_STRING(3), data=i)
        eb = struct.pack("<HHI", 8, 0, i) + struct.pack("<HBBI", 8, 0, 0x03, i)
        entry_blobs.append(eb)
        cur += len(eb)
    type_total = entries_start + cur
    type_chunk = (
        struct.pack("<HHIBBHII", 0x0201, type_hdr_sz, type_total, 1, 0, 0, n, entries_start)
        + bytes(cfg)
        + b"".join(struct.pack("<I", o) for o in entry_offsets)
        + b"".join(entry_blobs)
    )

    # ResTable_package (0x0200): header size = 288 bytes
    pkg_hdr_sz = 288
    pkg_name_u16 = package_name.encode("utf-16le")[:254].ljust(256, b"\x00")
    type_strs_off = pkg_hdr_sz
    key_strs_off = type_strs_off + len(type_pool)
    pkg_body = type_pool + key_pool + typespec + type_chunk
    pkg_total = pkg_hdr_sz + len(pkg_body)
    pkg_hdr = (
        struct.pack("<HHI", 0x0200, pkg_hdr_sz, pkg_total)
        + struct.pack("<I", 0x7F)
        + pkg_name_u16
        + struct.pack("<IIIII", type_strs_off, 1, key_strs_off, n, 0)
    )
    pkg_chunk = pkg_hdr + pkg_body

    table_total = 12 + len(g_pool) + len(pkg_chunk)
    return struct.pack("<HHII", 0x0002, 12, table_total, 1) + g_pool + pkg_chunk


def merkle_sha256_apk_v2(sections):
    """Compute Android APK Signature Scheme v2 SHA-256 content digest over 1 MiB chunks."""
    CHUNK_SZ = 1024 * 1024
    chunk_digests = []
    for sec in sections:
        pos = 0
        n = len(sec)
        while pos < n:
            part = sec[pos:pos + CHUNK_SZ]
            h = hashlib.sha256()
            h.update(b"\xa5")
            h.update(struct.pack("<I", len(part)))
            h.update(part)
            chunk_digests.append(h.digest())
            pos += CHUNK_SZ
    top = hashlib.sha256()
    top.update(b"\x5a")
    top.update(struct.pack("<I", len(chunk_digests)))
    for d in chunk_digests:
        top.update(d)
    return top.digest()


def lp_bytes(b):
    return struct.pack("<I", len(b)) + b


def sign_apk_v1_and_v2(entries, out_apk, key_pem, cert_der, cert_pem):
    """Package aligned ZIP (with 4-byte aligned uncompressed resources.arsc), sign with v1 + APK Signature Scheme v2."""
    # 1. Build v1 META-INF files
    mf_lines = ["Manifest-Version: 1.0", "Created-By: FideBookOS Builder 1.0", ""]
    sf_body_blocks = []
    for name, data, _ in entries:
        d_b64 = base64.b64encode(hashlib.sha256(data).digest()).decode()
        block = f"Name: {name}\r\nSHA-256-Digest: {d_b64}\r\n\r\n"
        mf_lines.append(block.rstrip("\r\n"))
        mf_lines.append("")
        sf_d = base64.b64encode(hashlib.sha256(block.encode()).digest()).decode()
        sf_body_blocks.append(f"Name: {name}\r\nSHA-256-Digest: {sf_d}\r\n\r\n")
    manifest_mf = ("\r\n".join(mf_lines).rstrip("\r\n") + "\r\n\r\n").encode()
    mf_main_d = base64.b64encode(hashlib.sha256(manifest_mf).digest()).decode()
    cert_sf = (
        f"Signature-Version: 1.0\r\nCreated-By: FideBookOS Builder 1.0\r\nSHA-256-Digest-Manifest: {mf_main_d}\r\n\r\n"
        + "".join(sf_body_blocks)
    ).encode()
    cert_rsa = subprocess.check_output(
        [
            "openssl", "cms", "-sign", "-binary", "-noattr", "-outform", "DER",
            "-md", "sha256", "-signer", str(cert_pem), "-inkey", str(key_pem),
        ],
        input=cert_sf,
    )

    all_entries = list(entries) + [
        ("META-INF/MANIFEST.MF", manifest_mf, zipfile.ZIP_DEFLATED),
        ("META-INF/CERT.SF", cert_sf, zipfile.ZIP_DEFLATED),
        ("META-INF/CERT.RSA", cert_rsa, zipfile.ZIP_DEFLATED),
    ]

    # 2. Write unsigned ZIP ensuring 4-byte alignment on STORED entries (especially resources.arsc)
    raw_buf = io.BytesIO()
    with zipfile.ZipFile(raw_buf, "w") as zf:
        for name, data, comp in all_entries:
            zi = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            zi.compress_type = comp
            zi.create_system = 3
            zi.external_attr = 0o644 << 16
            if comp == zipfile.ZIP_STORED:
                cur_off = raw_buf.tell()
                header_len = 30 + len(name.encode("utf-8"))
                pad = (4 - ((cur_off + header_len) % 4)) % 4
                zi.extra = b"\x00" * pad
            zf.writestr(zi, data)
    zip_bytes = raw_buf.getvalue()

    # Verify resources.arsc data offset % 4 == 0
    with zipfile.ZipFile(io.BytesIO(zip_bytes), "r") as zcheck:
        for zi in zcheck.infolist():
            if zi.filename == "resources.arsc":
                data_off = zi.header_offset + 30 + len(zi.filename.encode()) + len(zi.extra)
                assert data_off % 4 == 0, f"resources.arsc unaligned: {data_off}"

    # 3. Locate EOCD & Central Directory, insert APK Signature Scheme v2 block (0x7109871a)
    eocd_off = zip_bytes.rfind(b"PK\x05\x06")
    assert eocd_off > 0
    cd_size, cd_off = struct.unpack_from("<II", zip_bytes, eocd_off + 12)
    before_cd = zip_bytes[:cd_off]
    cd_bytes = zip_bytes[cd_off:eocd_off]
    eocd_bytes = bytearray(zip_bytes[eocd_off:])
    # Per APK v2 spec, digest uses EOCD with CD offset set to offset of APK Signing Block (= cd_off)
    struct.pack_into("<I", eocd_bytes, 16, cd_off)

    content_digest = merkle_sha256_apk_v2([before_cd, cd_bytes, bytes(eocd_bytes)])
    # algorithm ID 0x0103 = RSASSA-PKCS1-v1_5 with SHA256
    digests_seq = lp_bytes(lp_bytes(struct.pack("<I", 0x0103) + lp_bytes(content_digest)))
    certs_seq = lp_bytes(lp_bytes(cert_der))
    additional_attrs = lp_bytes(b"")
    signed_data = digests_seq + certs_seq + additional_attrs

    sig_bytes = subprocess.check_output(
        ["openssl", "dgst", "-sha256", "-sign", str(key_pem)],
        input=signed_data,
    )
    pub_der = subprocess.check_output(
        ["openssl", "pkey", "-in", str(key_pem), "-pubout", "-outform", "DER"]
    )
    signatures_seq = lp_bytes(lp_bytes(struct.pack("<I", 0x0103) + lp_bytes(sig_bytes)))
    signer = lp_bytes(lp_bytes(signed_data) + signatures_seq + lp_bytes(pub_der))
    v2_value = lp_bytes(signer)
    pair = struct.pack("<QI", 4 + len(v2_value), 0x7109871A) + v2_value
    # Pad signing block so total size is a multiple of 4096 if desired (or 8-byte aligned per spec)
    pad_need = (8 - (len(pair) % 8)) % 8
    if pad_need:
        # Add dummy padding ID 0x42726577 ("Verw") if needed; note pair is only non-8-aligned if v2_value % 8 != 4
        pad_val_len = (8 - ((12 + 0) % 8) + pad_need) % 8
        pair += struct.pack("<QI", 4 + pad_val_len, 0x42726577) + (b"\x00" * pad_val_len)

    block_size_field = len(pair) + 8 + 16
    apk_sig_block = (
        struct.pack("<Q", block_size_field)
        + pair
        + struct.pack("<Q", block_size_field)
        + b"APK Sig Block 42"
    )
    assert len(apk_sig_block) % 8 == 0

    new_cd_off = cd_off + len(apk_sig_block)
    final_eocd = bytearray(zip_bytes[eocd_off:])
    struct.pack_into("<I", final_eocd, 16, new_cd_off)
    out_apk.write_bytes(before_cd + apk_sig_block + cd_bytes + bytes(final_eocd))


def build_rro_apk(out_apk, pkg_name, target_pkg, label, icon_specs, key_pem, cert_der, cert_pem):
    """Build and sign a complete RRO overlay APK."""
    manifest_axml = build_rro_manifest_axml(pkg_name, target_pkg, label, priority=9999)
    drawable_entries = []
    zip_files = [("AndroidManifest.xml", manifest_axml, zipfile.ZIP_DEFLATED)]
    for res_name, png_bytes in icon_specs:
        rel_path = f"res/drawable-xxhdpi-v4/{res_name}.png"
        drawable_entries.append((res_name, rel_path))
        zip_files.append((rel_path, png_bytes, zipfile.ZIP_STORED))
    arsc = build_resources_arsc(pkg_name, drawable_entries)
    zip_files.insert(0, ("resources.arsc", arsc, zipfile.ZIP_STORED))
    sign_apk_v1_and_v2(zip_files, out_apk, key_pem, cert_der, cert_pem)


def png_bytes_of(im):
    b = io.BytesIO()
    im.save(b, format="PNG", optimize=True)
    return b.getvalue()


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    OVERLAY_DIR.mkdir(parents=True, exist_ok=True)

    print("1. Extracting crisp anti-aliased Google-gradient 'F' emblem...")
    logo_rgba = load_or_draw_google_f(512)
    logo_rgba.save(OUT_DIR / "fidebookos-logo-alpha.png")
    dark_logo = Image.new("RGB", (512, 512), (7, 9, 15))
    dark_logo.paste(logo_rgba, (0, 0), logo_rgba)
    dark_logo.save(OUT_DIR / "fidebookos-logo.png")

    print("2. Exporting 72x72 C RGBA header for fidebook-gui graphical installer...")
    write_c_logo_header(logo_rgba, REPO / "tools" / "fidebook_logo_rgba.h")

    print("3. Preparing 1920x1080 FideBookOS Google-gradient silk wallpaper...")
    wall_src = None
    for wp in SRC_WALL_CANDIDATES:
        if wp.exists():
            wall_src = Image.open(wp).convert("RGB")
            break
    if wall_src is None:
        wall_src = Image.new("RGB", (1920, 1080), (7, 9, 15))
    wall_1080 = wall_src.resize((1920, 1080), Image.Resampling.LANCZOS)
    wall_1080.save(OUT_DIR / "wallpaper.jpg", format="JPEG", quality=94, subsampling=0)

    boot_zip = OUT_DIR / "bootanimation.zip"
    if "--force" in sys.argv or not boot_zip.exists() or boot_zip.stat().st_size < 100000:
        print("4. Rendering 60 FPS motion-blur bootanimation.zip (1920x1080)...")
        build_bootanimation(logo_rgba, boot_zip)
    else:
        print("4. Keeping existing 60 FPS motion-blur bootanimation.zip...")

    print("5. Building & signing FideBookLauncherOverlay.apk and FideBookSettingsOverlay.apk...")
    icon_24 = logo_rgba.resize((72, 72), Image.Resampling.LANCZOS)      # 24dp @ xxhdpi
    icon_18 = logo_rgba.resize((54, 54), Image.Resampling.LANCZOS)      # 18dp @ xxhdpi
    icon_44 = Image.new("RGBA", (132, 132), (0, 0, 0, 0))               # 44dp button w/ centered 24dp 'F'
    icon_44.paste(icon_24, ((132 - 72) // 2, (132 - 72) // 2), icon_24)

    p24 = png_bytes_of(icon_24)
    p18 = png_bytes_of(icon_18)
    p44 = png_bytes_of(icon_44)

    with tempfile.TemporaryDirectory() as td:
        td_p = Path(td)
        key_pem = td_p / "key.pem"
        cert_pem = td_p / "cert.pem"
        cert_der = td_p / "cert.der"
        subprocess.run(
            [
                "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                "-keyout", str(key_pem), "-out", str(cert_pem),
                "-days", "10000", "-subj", "/CN=FideBookOS",
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        subprocess.run(
            ["openssl", "x509", "-in", str(cert_pem), "-outform", "DER", "-out", str(cert_der)],
            check=True,
        )
        c_der_bytes = cert_der.read_bytes()

        build_rro_apk(
            OVERLAY_DIR / "FideBookLauncherOverlay.apk",
            "org.fidebookos.launcher.overlay",
            "com.google.android.apps.nexuslauncher",
            "FideBookOS Dock & Launcher Branding",
            [
                ("ic_taskbar_all_apps_search_button_expressive_theme", p24),
                ("ic_taskbar_minimal_state_all_apps_search_button_expressive_theme", p24),
                ("ic_taskbar_all_apps_search_button", p44),
                ("ic_super_g_color_24", p24),
                ("ic_super_g_dynamic_24", p24),
            ],
            key_pem,
            c_der_bytes,
            cert_pem,
        )
        build_rro_apk(
            OVERLAY_DIR / "FideBookSettingsOverlay.apk",
            "org.fidebookos.settings.overlay",
            "com.android.settings",
            "FideBookOS Settings Branding",
            [
                ("ic_homepage_about", p24),
                ("ic_homepage_about_desktop", p24),
                ("ic_settings_about_device", p24),
                ("ic_settings_about_device_filled", p24),
                ("googleg_standard_color_18", p18),
            ],
            key_pem,
            c_der_bytes,
            cert_pem,
        )

    print("Branding build complete:")
    for f in sorted(OUT_DIR.rglob("*")):
        if f.is_file():
            print(f"  {f.relative_to(REPO)} ({f.stat().st_size:,} bytes)")


if __name__ == "__main__":
    main()
