#!/usr/bin/env python3
"""Slice Control Center SF Symbols 8 (iOS 27.3 / 24C5058a) from CoreGlyphs.bundle & CoreGlyphsPrivate.bundle
into compact, 100% Apple BOMStore-compliant Assets.car catalogs (<500 KB total)."""
import hashlib
import json
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SF_ROOT = Path("/var/minis/shared/ios27-controlcenter-extracted/rootfs-files/24C5058a__iPhone16,2/System/Library/PrivateFrameworks/SFSymbols.framework")
OUT_DIR = ROOT / "Resources/Glyphs27"

# Complete set of Control Center SF Symbols (CC18 Symbols/Controls + connectivity + modules + chrome + page rail)
TARGET_SYMBOLS = sorted({
    # CC18 Symbols/Controls & root Symbols PNGs
    "alarm.fill",
    "appletvremote.gen4.fill",
    "applewatch.radiowaves.left.and.right",
    "calculator.fill",
    "calculator",
    "camera.fill",
    "cellularbars",
    "lock.circle.dotted",
    "music.square.stack.fill",
    "network.connected.to.line.below.fill",
    "personalhotspot",
    "personalhotspot.slash",
    "plus.magnifyingglass",
    "qrcode.viewfinder",
    "stopwatch",
    "stopwatch.fill",
    "wallet.fill",
    "waveform",
    # Connectivity & wireless
    "airplane",
    "airdrop",
    "antenna.radiowaves.left.and.right",
    "antenna.radiowaves.left.and.right.slash",
    "bluetooth",
    "dot.radiowaves.left.and.right",
    "network",
    "wifi",
    "wifi.slash",
    "wifi.exclamationmark",
    "lock.shield.fill",
    "key.fill",
    "simcard",
    "simcard.2",
    "simcard.fill",
    "simcard.2.fill",
    "square.grid.2x2",
    "circle.grid.2x2.fill",
    # Core Control Center toggles & sliders
    "bell.fill",
    "bell.slash.fill",
    "flashlight.off.fill",
    "flashlight.on.fill",
    "lock.fill",
    "lock.rotation",
    "lock.open.rotation",
    "moon.fill",
    "moon.stars.fill",
    "sun.max.fill",
    "sun.min.fill",
    "speaker.fill",
    "speaker.wave.1.fill",
    "speaker.wave.2.fill",
    "speaker.wave.3.fill",
    "speaker.slash.fill",
    "battery.25percent",
    "battery.100percent",
    "record.circle",
    "timer",
    "rectangle.on.rectangle",
    "circle.lefthalf.filled",
    "circle.righthalf.filled",
    "sparkles",
    # Utility / media / gallery / chrome / page rail / audio / home / hearing
    "plus",
    "plus.circle.fill",
    "minus",
    "power",
    "xmark",
    "checkmark",
    "ellipsis",
    "exclamationmark.triangle.fill",
    "chevron.down.circle.fill",
    "chevron.up.chevron.down",
    "heart.fill",
    "music.note",
    "music.quarternote.3",
    "house.fill",
    "play",
    "play.fill",
    "pause.fill",
    "stop",
    "forward.fill",
    "backward.fill",
    "airplay.audio",
    "airplay.video",
    "headphones",
    "airpods",
    "airpods.gen3",
    "airpods.max",
    "airpods.pro",
    "beats.earphones",
    "beats.headphones",
    "beats.pill.fill",
    "beats.powerbeats3",
    "beats.powerbeats.pro",
    "beats.solobuds",
    "beats.studiobuds",
    "appletv.fill",
    "iphone",
    "macbook",
    "tv.and.mediabox",
    "vision.pro.fill",
    "ear",
    "ear.fill",
    "ear.badge.waveform",
    "ear.badge.checkmark.dots",
    "ear.trianglebadge.exclamationmark.dots",
    "hand.raised.fill",
    "hand.point.up.left.fill",
    "textformat.size",
    "figure.walk.motion",
    "accessibility",
    "accessibility.fill",
    "microphone",
    "microphone.fill",
    "microphone.slash.fill",
    "waveform.badge.microphone",
    "video",
    "video.fill",
    "magnifyingglass",
    "creditcard.fill",
    "text.pad.header",
    "square.and.pencil",
    "square.on.square",
    "square.2.layers.3d",
    "square.3.layers.3d.top.filled",
    "square.dashed",
    "switch.2",
    "puzzlepiece.extension.fill",
    "globe",
    "translate",
    "command",
    "shazam.logo.fill",
    "bolt.fill",
    "eye.fill",
    "bed.double.fill",
    "car.fill",
    "figure.run",
    "gamecontroller.fill",
    "book.fill",
    "person.fill",
    "person.fill.viewfinder",
    "person.wave.2.fill",
    "briefcase.fill",
    "lightbulb",
    "lightbulb.fill",
    "lightswitch.off",
    "fan.fill",
    "apple.homekit",
    "poweroutlet.type.c.fill",
    "poweroutlet.type.f.fill",
    "powerplug.fill",
    "thermometer.medium",
})


class BOMReader:
    def __init__(self, data: bytes):
        self.data = data
        assert data[:8] == b"BOMStore", "Not a BOMStore"
        _, _, idx_off, _, vars_off, _ = struct.unpack_from(">IIIIII", data, 8)
        blk_cnt = struct.unpack_from(">I", data, idx_off)[0]
        self.blocks = {}
        pos = idx_off + 4
        for i in range(blk_cnt):
            bo, bl = struct.unpack_from(">II", data, pos)
            pos += 8
            if bo and bl and bo + bl <= len(data):
                self.blocks[i] = (bo, bl)
        var_cnt = struct.unpack_from(">I", data, vars_off)[0]
        vpos = vars_off + 4
        self.vars = {}
        for _ in range(var_cnt):
            bi, nl = struct.unpack_from(">IB", data, vpos)
            vpos += 5
            vn = data[vpos:vpos + nl].decode("utf-8", "replace")
            vpos += nl
            self.vars[vn] = bi

    def read_block(self, idx: int) -> bytes:
        bo, bl = self.blocks[idx]
        return self.data[bo:bo + bl]

    def walk_tree(self, var_name: str):
        tb = self.read_block(self.vars[var_name])
        assert tb[:4] == b"tree"
        tver, root_idx, bsz, pcnt, unk = struct.unpack_from(">IIIII", tb, 4)
        immediate_key = (unk == 0x01000000)
        items = []

        def walk(nidx):
            nb = self.read_block(nidx)
            is_leaf, cnt, _, _ = struct.unpack_from(">HHII", nb, 0)
            q = 12
            if is_leaf:
                for _ in range(cnt):
                    vi, ki = struct.unpack_from(">II", nb, q)
                    q += 8
                    key = ki if immediate_key else self.read_block(ki)
                    items.append((key, self.read_block(vi)))
            else:
                for _ in range(cnt):
                    ch, _ = struct.unpack_from(">II", nb, q)
                    q += 8
                    walk(ch)
                last_ch = struct.unpack_from(">I", nb, q)[0]
                walk(last_ch)

        walk(root_idx)
        return {"tver": tver, "bsz": bsz, "unk": unk, "immediate_key": immediate_key, "items": items}


class BOMWriter:
    def __init__(self):
        # Block 0 is reserved null entry
        self.blocks = [None]
        self.vars = []

    def add_block(self, payload: bytes) -> int:
        idx = len(self.blocks)
        self.blocks.append(payload)
        return idx

    def add_var(self, name: str, blk_idx: int):
        self.vars.append((name, blk_idx))

    def add_tree(self, var_name: str, items, bsz: int, unk: int, immediate_key: bool):
        """Build 1-level or 2-level Apple BOM B-tree preserving sorted item order."""
        max_per_leaf = 256 if bsz >= 4096 else 100
        # Allocate key/value blocks first
        pairs = []
        for k, v in items:
            vi = self.add_block(v)
            ki = k if immediate_key else self.add_block(k)
            pairs.append((vi, ki))

        if len(pairs) <= max_per_leaf:
            leaf_buf = bytearray(max(bsz, 12 + len(pairs) * 8))
            struct.pack_into(">HHII", leaf_buf, 0, 1, len(pairs), 0, 0)
            for i, (vi, ki) in enumerate(pairs):
                struct.pack_into(">II", leaf_buf, 12 + i * 8, vi, ki)
            root_idx = self.add_block(bytes(leaf_buf))
        else:
            chunks = [pairs[i:i + max_per_leaf] for i in range(0, len(pairs), max_per_leaf)]
            assert len(chunks) <= 450, f"Too many chunks ({len(chunks)}) for 2-level tree"
            # Pre-reserve leaf block indices so fwd/bwd links are exact
            leaf_indices = [self.add_block(b"") for _ in chunks]
            sep_keys = []
            for ci, chunk in enumerate(chunks):
                fwd = leaf_indices[ci + 1] if ci + 1 < len(chunks) else 0
                bwd = leaf_indices[ci - 1] if ci > 0 else 0
                leaf_buf = bytearray(max(bsz, 12 + len(chunk) * 8))
                struct.pack_into(">HHII", leaf_buf, 0, 1, len(chunk), fwd, bwd)
                for i, (vi, ki) in enumerate(chunk):
                    struct.pack_into(">II", leaf_buf, 12 + i * 8, vi, ki)
                self.blocks[leaf_indices[ci]] = bytes(leaf_buf)
                # Separator key is last key of chunk (matches Apple CoreGlyphs BOM convention)
                sep_keys.append(chunk[-1][1])
            # Internal root node: (len(chunks)-1) pairs of (child_i, sep_key_i) + trailing child_last
            int_cnt = len(chunks) - 1
            root_buf = bytearray(max(bsz, 12 + int_cnt * 8 + 8))
            struct.pack_into(">HHII", root_buf, 0, 0, int_cnt, 0, 0)
            for i in range(int_cnt):
                struct.pack_into(">II", root_buf, 12 + i * 8, leaf_indices[i], sep_keys[i])
            struct.pack_into(">I", root_buf, 12 + int_cnt * 8, leaf_indices[-1])
            root_idx = self.add_block(bytes(root_buf))

        tree_hdr = struct.pack(">4sIIIIIB", b"tree", 1, root_idx, bsz, len(pairs), unk, 0)
        # Standard Apple tree block is 29 bytes: "tree"(4) + ver(4) + root(4) + bsz(4) + count(4) + unk(4) + pad(5)
        tree_hdr = struct.pack(">4sIIIII", b"tree", 1, root_idx, bsz, len(pairs), unk) + b"\x00\x00\x00\x00\x00"
        assert len(tree_hdr) == 29
        tree_blk = self.add_block(tree_hdr)
        self.add_var(var_name, tree_blk)

    def serialize(self) -> bytes:
        out = bytearray(512)
        offsets = [(0, 0)]
        for blk in self.blocks[1:]:
            # 16-byte align each block
            pad = (-len(out)) & 15
            if pad:
                out.extend(b"\x00" * pad)
            off = len(out)
            out.extend(blk)
            offsets.append((off, len(blk)))

        # Vars table
        pad = (-len(out)) & 15
        if pad:
            out.extend(b"\x00" * pad)
        vars_off = len(out)
        vbuf = bytearray()
        vbuf.extend(struct.pack(">I", len(self.vars)))
        for name, bi in self.vars:
            nb = name.encode("utf-8")
            vbuf.extend(struct.pack(">IB", bi, len(nb)))
            vbuf.extend(nb)
        out.extend(vbuf)
        vars_len = len(vbuf)

        # Block index table + empty free list
        pad = (-len(out)) & 15
        if pad:
            out.extend(b"\x00" * pad)
        idx_off = len(out)
        ibuf = bytearray()
        ibuf.extend(struct.pack(">I", len(offsets)))
        for bo, bl in offsets:
            ibuf.extend(struct.pack(">II", bo, bl))
        # free list: count=0 + 2 empty (0,0) slots (16 bytes), matching Apple CoreGlyphsPriority
        ibuf.extend(struct.pack(">I", 0))
        ibuf.extend(b"\x00" * 16)
        out.extend(ibuf)
        idx_len = len(ibuf)

        num_used = len(offsets) - 1
        struct.pack_into(">8sIIIIII", out, 0, b"BOMStore", 1, num_used, idx_off, idx_len, vars_off, vars_len)
        return bytes(out)


def slice_catalog(src_car: Path, dst_car: Path, wanted: set):
    reader = BOMReader(src_car.read_bytes())

    # 1. Read KEYFORMAT to locate Identifier attribute (17)
    kf = reader.read_block(reader.vars["KEYFORMAT"])
    ktag, kver, kcnt = struct.unpack_from("<4sII", kf, 0)
    assert ktag == b"tmfk"
    kattrs = list(struct.unpack_from(f"<{kcnt}I", kf, 12))
    id_pos = kattrs.index(17)

    # 2. Filter FACETKEYS preserving exact Apple sort order
    fk_tree = reader.walk_tree("FACETKEYS")
    matched_facets = []
    id_to_name = {}
    for k, v in fk_tree["items"]:
        name = k.decode("utf-8", "replace").rstrip("\x00")
        if name in wanted:
            _, _, nattr = struct.unpack_from("<HHH", v, 0)
            attrs = dict(struct.unpack_from("<HH", v, 6 + 4 * i) for i in range(nattr))
            rid = attrs.get(17)
            if rid is not None:
                matched_facets.append((k, v))
                id_to_name[rid] = name

    # 3. Filter RENDITIONS preserving exact Apple sort order (keep SVG/PDF vector glyphs, skip GA8 packed atlases)
    rd_tree = reader.walk_tree("RENDITIONS")
    matched_rends = []
    per_symbol_counts = {}
    for k, v in rd_tree["items"]:
        vals = struct.unpack_from(f"<{kcnt}H", k, 0)
        rid = vals[id_pos]
        if rid not in id_to_name:
            continue
        if len(v) < 184 or v[:4] != b"ISTC":
            continue
        _, _, _, _, _, pf = struct.unpack_from("<IIIIII", v, 4)
        pf_bytes = struct.pack("<I", pf)[::-1]
        if pf_bytes not in (b"SVG ", b"PDF "):
            continue
        matched_rends.append((k, v))
        nm = id_to_name[rid]
        per_symbol_counts[nm] = per_symbol_counts.get(nm, 0) + 1

    # 4. Filter BITMAPKEYS (if present)
    bm_tree = reader.walk_tree("BITMAPKEYS") if "BITMAPKEYS" in reader.vars else None
    matched_bm = []
    if bm_tree:
        for k, v in bm_tree["items"]:
            if k in id_to_name:
                matched_bm.append((k, v))

    # 5. Update CARHEADER rendition count
    hdr = bytearray(reader.read_block(reader.vars["CARHEADER"]))
    assert hdr[:4] == b"RATC"
    struct.pack_into("<I", hdr, 16, len(matched_rends))

    # 6. Write compact BOMStore
    w = BOMWriter()
    w.add_var("CARHEADER", w.add_block(bytes(hdr)))
    if "EXTENDED_METADATA" in reader.vars:
        w.add_var("EXTENDED_METADATA", w.add_block(reader.read_block(reader.vars["EXTENDED_METADATA"])))
    w.add_var("KEYFORMAT", w.add_block(kf))
    if "APPEARANCEKEYS" in reader.vars:
        ap = reader.walk_tree("APPEARANCEKEYS")
        w.add_tree("APPEARANCEKEYS", ap["items"], ap["bsz"], ap["unk"], ap["immediate_key"])
    w.add_tree("FACETKEYS", matched_facets, fk_tree["bsz"], fk_tree["unk"], fk_tree["immediate_key"])
    w.add_tree("RENDITIONS", matched_rends, rd_tree["bsz"], rd_tree["unk"], rd_tree["immediate_key"])
    if bm_tree and matched_bm:
        w.add_tree("BITMAPKEYS", matched_bm, bm_tree["bsz"], bm_tree["unk"], bm_tree["immediate_key"])

    blob = w.serialize()
    dst_car.parent.mkdir(parents=True, exist_ok=True)
    dst_car.write_bytes(blob)

    # 7. Strict round-trip verification of written BOMStore
    verify = BOMReader(blob)
    v_fk = verify.walk_tree("FACETKEYS")["items"]
    v_rd = verify.walk_tree("RENDITIONS")["items"]
    assert len(v_fk) == len(matched_facets), "FACETKEYS round-trip mismatch"
    assert len(v_rd) == len(matched_rends), "RENDITIONS round-trip mismatch"
    for (k1, v1), (k2, v2) in zip(matched_facets, v_fk):
        assert k1 == k2 and v1 == v2
    for (k1, v1), (k2, v2) in zip(matched_rends, v_rd):
        assert k1 == k2 and v1 == v2

    return {
        "file": dst_car.name,
        "size": len(blob),
        "sha256": hashlib.sha256(blob).hexdigest(),
        "facets": len(matched_facets),
        "renditions": len(matched_rends),
        "symbols": per_symbol_counts,
    }


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    pub_info = slice_catalog(
        SF_ROOT / "CoreGlyphs.bundle/Assets.car",
        OUT_DIR / "iOS27GlyphsPublic.car",
        set(TARGET_SYMBOLS),
    )
    remaining = set(TARGET_SYMBOLS) - set(pub_info["symbols"].keys())
    priv_info = slice_catalog(
        SF_ROOT / "CoreGlyphsPrivate.bundle/Assets.car",
        OUT_DIR / "iOS27GlyphsPrivate.car",
        remaining,
    )
    all_found = set(pub_info["symbols"].keys()) | set(priv_info["symbols"].keys())
    missing = sorted(set(TARGET_SYMBOLS) - all_found)
    manifest = {
        "source_firmware": "iPhone16,2_27.3_24C5058a",
        "sfsymbols_release": "2026.3 (iOS 27.3)",
        "public": pub_info,
        "private": priv_info,
        "total_symbols": len(all_found),
        "missing": missing,
        "aliases": {
            "airplayaudio": "airplay.audio",
            "airplayvideo": "airplay.video",
            "airpodsmax": "airpods.max",
            "airpodspro": "airpods.pro",
            "beats.powerbeatspro": "beats.powerbeats.pro",
            "ear.and.waveform": "ear.badge.waveform",
            "fanblades.fill": "fan.fill",
            "homekit": "apple.homekit",
            "mic": "microphone",
            "mic.fill": "microphone.fill",
            "mic.slash.fill": "microphone.slash.fill",
            "note.text": "text.pad.header",
            "square.3.stack.3d.top.fill": "square.3.layers.3d.top.filled",
            "waveform.and.mic": "waveform.badge.microphone",
        },
    }
    (OUT_DIR / "symbols_manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n")
    print(f"SLICED_27_GLYPHS public={pub_info['facets']}({pub_info['size']}B) private={priv_info['facets']}({priv_info['size']}B) total={len(all_found)} missing={missing}")


if __name__ == "__main__":
    main()
