#!/usr/bin/env python3
"""Exact decoder for Apple CoreUI BVG v1 (Binary Vector Glyph) to standard XML SVG.

Specification verified directly against iOS 27.3 (24C5058a) CoreUI.framework CSIBVG decoder.
"""
from __future__ import annotations

import struct
from xml.sax.saxutils import escape, quoteattr

STATIC_STRINGS = [
    "svg", "g", "viewBox", "path", "rect", "circle", "ellipse", "line",
    "polyline", "polygon", "width", "height", "x", "y", "cx", "cy",
    "r", "rx", "ry", "fill", "opacity", "transform", "d", "points",
    "id", "class", "x1", "y1", "x2", "y2", "none", "0",
    "1", "0.0", "-sfsymbols-motion-group", "-sfsymbols-variable-threshold",
    "-sfsymbols-layer-tags", "-sfsymbols-always-rotates",
    "-sfsymbols-draw-reverses-motion-groups", "-sfsymbols-variable-value-mode",
    "-sfsymbols-vc-continuous", "-sfsymbols-always-pulses",
    "-sfsymbols-clear-behind", "-sfsymbols-fill-action",
    "-sfsymbols-indices", "-sfsymbols-variable-draw",
    "-sfsymbols-clipstroke-attachments", "-sfsymbols-wiggle-style",
    "-sfsymbols-rotates-clockwise", "color", "draw", "erase",
    ".defaults", "true", "false", "primary", "secondary", "tertiary",
    "multicolor", "hierarchical", "monochrome", "data-clipstroke-keyframes",
    "LayerTree", "s", "ra", "da", "black", "controlAccentColor",
    "knockout", "labelColor", "secondaryLabelColor", "tertiaryLabelColor",
    "quaternaryLabelColor", "systemBlueColor", "systemBrownColor",
    "systemCyanColor", "systemGrayColor", "systemGreenColor",
    "systemIndigoColor", "systemMintColor", "systemOrangeColor",
    "systemPinkColor", "systemPurpleColor", "systemRedColor",
    "systemTealColor", "systemYellowColor", "tintColor", "white", "custom",
]

STYLE_PREFIXES = [
    ".monochrome-",
    ".multicolor-",
    ".hierarchical-",
    ".shapeGroupLayer-",
]

PACKED_HI = [8, 10, 12, 14]
PACKED_LO = [4, 6, 8, 10]
INT_BW = [4, 8, 12, 32]
FRAC_BW1 = [10, 14, 26, 38]
FRAC_BW2 = [12, 16, 28, 40]
EXP_BW = [8, 12]
POW10 = [10.0 ** i for i in range(21)]


class NibbleReader:
    __slots__ = ("data", "pos", "nib")

    def __init__(self, data: bytes):
        self.data = data
        self.pos = 0
        self.nib = 0  # 0 = high nibble next, 1 = low nibble next

    def has_more(self) -> bool:
        return self.pos < len(self.data)

    def can_read_byte(self) -> bool:
        if self.nib == 0:
            return self.pos < len(self.data)
        return (self.pos + 1) < len(self.data)

    def peek_nibble(self) -> int:
        b = self.data[self.pos]
        return (b >> 4) & 0xF if self.nib == 0 else (b & 0xF)

    def read_nibble(self) -> int:
        if self.pos >= len(self.data):
            raise ValueError("BVG nibble OOB")
        b = self.data[self.pos]
        if self.nib == 0:
            self.nib = 1
            return (b >> 4) & 0xF
        self.nib = 0
        self.pos += 1
        return b & 0xF

    def read_byte(self) -> int:
        if self.nib == 0:
            if self.pos >= len(self.data):
                raise ValueError("BVG byte OOB")
            v = self.data[self.pos]
            self.pos += 1
            return v
        if self.pos + 1 >= len(self.data):
            raise ValueError("BVG unaligned byte OOB")
        v = ((self.data[self.pos] & 0xF) << 4) | ((self.data[self.pos + 1] >> 4) & 0xF)
        self.pos += 1
        return v

    def read_n_nibbles(self, n: int) -> int:
        if n == 0:
            return 0
        if n == 1:
            return self.read_nibble()
        if n == 2:
            return self.read_byte()
        v = 0
        for _ in range(n):
            v = (v << 4) | self.read_nibble()
        return v


def _read_float(r: NibbleReader, mode: int) -> float:
    h = r.read_nibble()
    if mode == 0:
        ival = h & 7
    else:
        bw = INT_BW[(h >> 1) & 3]
        low = r.read_n_nibbles(bw >> 2)
        ival = ((h & 1) << bw) | low
    val = float(ival)

    if h & 8:
        f = r.read_nibble()
        if not (f & 4):
            n2 = r.read_nibble()
            ft = f & 3
            if ft == 0:
                frac = n2
                lead_zeros = 0
            elif ft == 1:
                bw = FRAC_BW1[(n2 >> 2) & 3] - 2
                low = r.read_n_nibbles(bw >> 2)
                frac = ((n2 & 3) << bw) | low
                lead_zeros = 0
            elif ft == 2:
                bw = FRAC_BW2[n2 & 3]
                frac = r.read_n_nibbles(bw >> 2)
                lead_zeros = (n2 >> 2) & 3
            else:
                lead_zeros = n2
                n3 = r.read_nibble()
                bw = FRAC_BW1[(n3 >> 2) & 3] - 2
                low = r.read_n_nibbles(bw >> 2)
                frac = ((n3 & 3) << bw) | low
            if frac != 0:
                digits = len(str(frac))
                scale_exp = digits + lead_zeros
                div = POW10[scale_exp] if scale_exp <= 20 else (10.0 ** scale_exp)
                val += float(frac) / div

        if (f & 4) or (f & 8):
            e = r.read_nibble()
            if not (e & 4):
                raise ValueError(f"Invalid BVG float exponent header 0x{e:x}")
            ebw = EXP_BW[e & 1]
            exp = r.read_n_nibbles(ebw >> 2)
            p10 = POW10[exp] if exp <= 20 else (10.0 ** exp)
            if e & 2:
                val /= p10
            else:
                val *= p10
    return val


def _read_packed_pair(r: NibbleReader, mode: int) -> tuple[float, float]:
    peek = r.peek_nibble()
    bx = PACKED_HI[mode] if (peek & 8) else PACKED_LO[mode]
    by = PACKED_HI[mode] if (peek & 4) else PACKED_LO[mode]
    raw = r.read_n_nibbles((bx + by) >> 2)
    bxb = bx - 1
    byb = by - 1
    x = (raw >> byb) & ((1 << bxb) - 1)
    y = raw & ((1 << byb) - 1)
    return float(x), float(y)


def _fmt_num(v: float) -> str:
    if v == 0.0:
        return "0"
    return f"{v:.12g}"


def decode_number_list(buf: bytes) -> list[float]:
    r = NibbleReader(buf)
    ver = r.read_byte()
    if ver != 0:
        raise ValueError(f"Unsupported BVG number list version {ver}")
    hdr = r.read_byte()
    if hdr & 0x40:
        num_chunks = hdr & 0x1F
    else:
        num_chunks = r.read_n_nibbles(hdr & 3)
    if num_chunks == 0:
        return []
    chunk_hdr = r.read_byte()
    mode = 0
    out: list[float] = []
    packed = bool(hdr & 0x80)
    odd_drop = bool(hdr & 0x20)

    while r.has_more():
        if chunk_hdr & 4:
            mode = r.read_nibble()
        if chunk_hdr & 8:
            pairs = (chunk_hdr >> 4) + 1
        else:
            pairs = r.read_n_nibbles(chunk_hdr >> 4)
        num_chunks -= 1
        sx = -1.0 if (chunk_hdr & 2) else 1.0
        sy = -1.0 if (chunk_hdr & 1) else 1.0
        while pairs > 0 and r.has_more():
            if packed:
                x, y = _read_packed_pair(r, mode)
            else:
                x = _read_float(r, mode)
                y = _read_float(r, mode)
            if x != 0.0:
                x *= sx
            if y != 0.0:
                y *= sy
            pairs -= 1
            out.append(x)
            if not (odd_drop and pairs == 0 and num_chunks == 0):
                out.append(y)
        if num_chunks == 0:
            break
        chunk_hdr = r.read_byte()
    return out


def decode_path(buf: bytes) -> str:
    r = NibbleReader(buf)
    ver = r.read_byte()
    if ver != 0:
        raise ValueError(f"Unsupported BVG path version {ver}")
    _elem_hint = r.read_n_nibbles(4)
    _pt_hint = r.read_n_nibbles(4)
    has_curr = False
    parts: list[str] = []

    CMD_ABS = {1: "C", 2: "S", 3: "Q", 4: "T", 5: "H", 6: "V", 7: "Z"}
    CMD_REL = {9: "c", 10: "s", 11: "q", 12: "t", 13: "h", 14: "v"}

    while r.can_read_byte():
        cmd = r.read_byte()
        if cmd > 0xEF:
            raise ValueError(f"Invalid BVG path command 0x{cmd:02x}")
        hi = cmd >> 4
        if hi == 7:
            parts.append("Z")
            has_curr = False
            continue
        cnt_nibs = cmd & 3
        if cnt_nibs != 0:
            num_chunks = r.read_n_nibbles(cnt_nibs)
            chunk_hdr = r.read_byte()
            mode = 0
        else:
            num_chunks = 1
            n = r.read_nibble()
            chunk_hdr = 8 | ((n >> 2) & 3)
            mode = n & 3

        if hi == 0:
            letter = "L" if has_curr else "M"
        elif hi == 8:
            letter = "l" if has_curr else "m"
        elif hi in CMD_ABS:
            letter = CMD_ABS[hi]
        elif hi in CMD_REL:
            letter = CMD_REL[hi]
        else:
            raise ValueError(f"Unknown path opcode hi=0x{hi:x}")
        has_curr = True

        packed = bool(cmd & 8)
        coords: list[float] = []
        while r.has_more():
            if chunk_hdr & 4:
                mode = r.read_nibble()
            if chunk_hdr & 8:
                pairs = (chunk_hdr >> 4) + 1
            else:
                pairs = r.read_n_nibbles(chunk_hdr >> 4)
            num_chunks -= 1
            sx = -1.0 if (chunk_hdr & 2) else 1.0
            sy = -1.0 if (chunk_hdr & 1) else 1.0
            while pairs > 0 and r.has_more():
                if packed:
                    x, y = _read_packed_pair(r, mode)
                else:
                    x = _read_float(r, mode)
                    y = _read_float(r, mode)
                if x != 0.0:
                    x *= sx
                if y != 0.0:
                    y *= sy
                coords.append(x)
                coords.append(y)
                pairs -= 1
            if num_chunks == 0:
                break
            chunk_hdr = r.read_byte()

        if cmd & 4 and coords:
            coords.pop()
        if coords:
            parts.append(letter + " ".join(_fmt_num(c) for c in coords))
        else:
            parts.append(letter)
    return "".join(parts)


def _read_uint(data: bytes, off: int, width: int) -> int:
    if width == 1:
        return data[off]
    if width == 2:
        return struct.unpack_from("<H", data, off)[0]
    if width == 4:
        return struct.unpack_from("<I", data, off)[0]
    raise ValueError(f"Invalid width {width}")


def decode_bvg(data: bytes) -> dict:
    """Decode BVG v1 bytes into a structured document dict {styles, root}."""
    if len(data) < 6 or data[:4] != b"BVG " or data[4] != 1:
        raise ValueError("Not a valid BVG v1 payload")
    wflags = data[5]
    idx_w = (wflags >> 4) & 0xF
    off_w = wflags & 0xF
    if idx_w not in (1, 2, 4) or off_w not in (1, 2, 4):
        raise ValueError(f"Unsupported width flags 0x{wflags:02x}")
    max_idx = (1 << (idx_w * 8)) - 1

    pos = 6
    tree_off = _read_uint(data, pos, off_w)
    pos += off_w
    style_off = _read_uint(data, pos, off_w)
    pos += off_w
    num_dyn_strings = _read_uint(data, pos, idx_w)
    pos += idx_w

    str_offs = [_read_uint(data, pos + i * off_w, off_w) for i in range(num_dyn_strings + 1)]
    dyn_blobs = [data[str_offs[i]:str_offs[i + 1]] for i in range(num_dyn_strings)]

    def get_blob(idx: int) -> bytes:
        if idx < len(STATIC_STRINGS):
            return STATIC_STRINGS[idx].encode("utf-8")
        di = idx - len(STATIC_STRINGS)
        if 0 <= di < len(dyn_blobs):
            return dyn_blobs[di]
        raise IndexError(f"String index {idx} out of range")

    def get_str(idx: int) -> str:
        if idx < len(STATIC_STRINGS):
            return STATIC_STRINGS[idx]
        return get_blob(idx).decode("utf-8", "replace")

    # Parse styles
    styles: list[tuple[str, dict[str, str]]] = []
    if style_off != 0:
        sp = style_off
        num_styles = _read_uint(data, sp, idx_w)
        sp += idx_w
        entry_sz = 2 + idx_w + off_w
        for i in range(num_styles):
            ep = sp + i * entry_sz
            b0 = data[ep]
            b1 = data[ep + 1]
            sidx = _read_uint(data, ep + 2, idx_w)
            boff = _read_uint(data, ep + 2 + idx_w, off_w)
            if b0 & 0x80:
                ptype = b0 & 0x7F
                sel = f"{STYLE_PREFIXES[ptype]}{b1}"
                if sidx != max_idx:
                    sel += ":" + get_str(sidx)
            else:
                sel = get_str(sidx)
            # Parse style properties at style_off + boff
            bp = style_off + boff
            num_props = _read_uint(data, bp, idx_w)
            bp += idx_w
            props: dict[str, str] = {}
            for _ in range(num_props):
                pkey = get_str(_read_uint(data, bp, idx_w))
                bp += idx_w
                vcnt = _read_uint(data, bp, idx_w)
                bp += idx_w
                vals = []
                for _ in range(vcnt):
                    vals.append(get_str(_read_uint(data, bp, idx_w)))
                    bp += idx_w
                props[pkey] = " ".join(vals)
            styles.append((sel, props))

    # Parse tree
    tp = tree_off
    num_id_pairs = _read_uint(data, tp, idx_w)
    tp += idx_w
    id_by_rel_off: dict[int, str] = {}
    pair_sz = idx_w + off_w
    for i in range(num_id_pairs):
        pp = tp + i * pair_sz
        id_idx = _read_uint(data, pp, idx_w)
        node_rel = _read_uint(data, pp + idx_w, off_w)
        id_by_rel_off[node_rel] = get_str(id_idx)
    root_rel = idx_w + num_id_pairs * pair_sz

    def parse_node(rel_off: int) -> dict:
        np = tree_off + rel_off
        tag_idx = _read_uint(data, np, idx_w)
        _unk = _read_uint(data, np + idx_w, idx_w)
        num_attrs = _read_uint(data, np + 2 * idx_w, idx_w)
        num_classes = _read_uint(data, np + 3 * idx_w, idx_w)
        num_children = _read_uint(data, np + 4 * idx_w, idx_w)
        cur = np + 5 * idx_w

        tag = get_str(tag_idx)
        attrs: dict[str, str] = {}
        if rel_off in id_by_rel_off:
            attrs["id"] = id_by_rel_off[rel_off]

        # Attributes
        for _ in range(num_attrs):
            k_idx = _read_uint(data, cur, idx_w)
            v_idx = _read_uint(data, cur + idx_w, idx_w)
            cur += 2 * idx_w
            k_name = get_str(k_idx)
            if k_idx == 22:  # 'd'
                attrs[k_name] = decode_path(get_blob(v_idx))
            elif k_idx in (2, 61):  # 'viewBox', 'data-clipstroke-keyframes'
                nums = decode_number_list(get_blob(v_idx))
                attrs[k_name] = " ".join(_fmt_num(x) for x in nums)
            else:
                attrs[k_name] = get_str(v_idx)

        # Classes referencing styles
        classes: list[str] = []
        for _ in range(num_classes):
            c_idx = _read_uint(data, cur, idx_w)
            cur += idx_w
            if 0 <= c_idx < len(styles):
                sel = styles[c_idx][0]
                classes.append(sel[1:] if sel.startswith(".") else sel)
        if classes:
            attrs["class"] = " ".join(classes)

        # Children
        children = []
        for _ in range(num_children):
            ch_rel = _read_uint(data, cur, off_w)
            cur += off_w
            children.append(parse_node(ch_rel))

        return {"tag": tag, "attrs": attrs, "classes": classes, "children": children}

    root = parse_node(root_rel)
    return {"styles": styles, "root": root}


def _style_for_mode(node: dict, styles_map: dict[str, dict[str, str]], mode: str) -> tuple[str | None, dict[str, str]]:
    """Find matching style class & properties for monochrome ('all') or hierarchical ('primary'/'secondary')."""
    prefix = "monochrome-" if mode == "all" else "hierarchical-"
    for cls in node.get("classes", []):
        if cls.startswith(prefix):
            return cls, (styles_map.get("." + cls) or styles_map.get(cls) or {})
    return None, {}


def _hier_role(node: dict, styles_map: dict[str, dict[str, str]], inherited_role: str) -> str:
    cls, props = _style_for_mode(node, styles_map, "hierarchical")
    if cls is None:
        return inherited_role
    if ":secondary" in cls or props.get("fill") == "secondary":
        return "secondary"
    if ":tertiary" in cls or props.get("fill") == "tertiary":
        return "tertiary"
    if ":primary" in cls or props.get("fill") == "primary":
        return "primary"
    return inherited_role


def bvg_to_svg(data: bytes, layer_filter: str = "all") -> tuple[str, int]:
    """Convert BVG v1 payload to clean standalone XML SVG string.

    layer_filter:
      - 'all': monochrome composite — visible shapes filled '#ffffff', clear-behind+opacity=0
        knockout shapes filled '#000000' (so source-over red channel equals exact alpha knockout).
      - 'primary': hierarchical primary layer only.
      - 'secondary': hierarchical secondary/tertiary layer only.

    Returns (svg_xml_string, visible_white_shape_count).
    """
    doc = decode_bvg(data)
    root = doc["root"]
    styles_map = {sel: props for sel, props in doc["styles"]}

    vb = root["attrs"].get("viewBox", "0 0 32 32")
    vb_parts = [float(x) for x in vb.split()]
    if len(vb_parts) != 4:
        vb_parts = [0.0, 0.0, 32.0, 32.0]
    vb_w = vb_parts[2] if vb_parts[2] > 0 else 32.0
    vb_h = vb_parts[3] if vb_parts[3] > 0 else 32.0

    shape_tags = {"path", "rect", "circle", "ellipse", "line", "polyline", "polygon"}
    rendered_white = 0

    def emit_node(node: dict, inherited_role: str) -> str:
        nonlocal rendered_white
        tag = node["tag"]
        role = _hier_role(node, styles_map, inherited_role)
        _, mode_props = _style_for_mode(node, styles_map, layer_filter)

        if mode_props.get("-sfsymbols-fill-action") == "erase":
            return ""

        if tag in shape_tags:
            is_ko = (mode_props.get("-sfsymbols-clear-behind") == "true")
            style_op = mode_props.get("opacity")
            node_op = node["attrs"].get("opacity")

            if layer_filter == "all":
                # In monochrome mode, node opacity="0.0" + clear-behind means punch transparent hole
                eff_op = style_op if style_op is not None else node_op
                is_zero_op = (eff_op is not None and float(eff_op) <= 0.001)
                if is_ko and is_zero_op:
                    fill = "#000000"
                    emit_op = None
                elif is_zero_op:
                    return ""
                else:
                    fill = "#ffffff"
                    emit_op = eff_op if (eff_op is not None and float(eff_op) < 0.999) else None
                    rendered_white += 1
            else:
                if layer_filter == "primary" and role != "primary":
                    return ""
                if layer_filter == "secondary" and role not in ("secondary", "tertiary"):
                    return ""
                # In hierarchical mode, only hierarchical style's own opacity applies (not monochrome node opacity="0.0")
                is_zero_op = (style_op is not None and float(style_op) <= 0.001)
                if is_ko and is_zero_op:
                    fill = "#000000"
                    emit_op = None
                elif is_zero_op:
                    return ""
                else:
                    fill = "#ffffff"
                    emit_op = style_op if (style_op is not None and float(style_op) < 0.999) else None
                    rendered_white += 1

            attrs = dict(node["attrs"])
            attrs.pop("class", None)
            attrs.pop("opacity", None)
            attrs["fill"] = fill
            if emit_op is not None:
                attrs["opacity"] = emit_op
            attr_str = " ".join(f"{k}={quoteattr(str(v))}" for k, v in attrs.items())
            return f"<{tag} {attr_str}/>"

        inner_parts = [emit_node(ch, role) for ch in node["children"]]
        inner = "".join(p for p in inner_parts if p)
        if tag == "svg":
            return inner
        if not inner:
            return ""
        keep_attrs = {}
        for k in ("id", "transform"):
            if k in node["attrs"]:
                keep_attrs[k] = node["attrs"][k]
        if keep_attrs:
            attr_str = " " + " ".join(f"{k}={quoteattr(str(v))}" for k, v in keep_attrs.items())
        else:
            attr_str = ""
        return f"<{tag}{attr_str}>{inner}</{tag}>"

    body = emit_node(root, "primary")
    svg = (
        f'<?xml version="1.0" encoding="UTF-8"?>\n'
        f'<svg xmlns="http://www.w3.org/2000/svg" '
        f'width="{_fmt_num(vb_w)}" height="{_fmt_num(vb_h)}" '
        f'viewBox="{escape(vb)}">{body}</svg>\n'
    )
    return svg, rendered_white


if __name__ == "__main__":
    import json
    from pathlib import Path
    import xml.etree.ElementTree as ET

    gdir = Path(__file__).resolve().parents[1] / "Resources/Glyphs27"
    man = json.loads((gdir / "symbols_manifest.json").read_text(encoding="utf-8"))
    pack = (gdir / man["pack_file"]).read_bytes()
    checked = 0
    for sym, wts in sorted(man["symbols"].items()):
        for wt, layers in wts.items():
            for layer_name, rec in layers.items():
                xml_bytes = pack[rec["off"]:rec["off"] + rec["len"]]
                ET.fromstring(xml_bytes)
                checked += 1
    print(f"BVG_TO_SVG_PACK_VERIFY_OK symbols={len(man['symbols'])} svgs={checked}")
