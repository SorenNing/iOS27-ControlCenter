#!/usr/bin/env python3
"""Extract iOS 27.3 (24C5058a) Control Center SF Symbols 8 CSI + raw BVG vector payloads
from CoreGlyphs.bundle & CoreGlyphsPrivate.bundle into a compact verified binary pack."""
import hashlib
import json
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SF_ROOT = Path("/var/minis/shared/ios27-controlcenter-extracted/rootfs-files/24C5058a__iPhone16,2/System/Library/PrivateFrameworks/SFSymbols.framework")
OUT_DIR = ROOT / "Resources/Glyphs27"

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

ALIASES = {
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
}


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


def extract_bvg_from_csi(csi: bytes) -> bytes:
    assert len(csi) >= 184 and csi[:4] == b"ISTC"
    info_len, _ = struct.unpack_from("<II", csi, 168)
    po = 184 + info_len
    if csi[po:po + 4] != b"DWAR":
        po = csi.find(b"DWAR", max(168, po - 16))
    assert po >= 168 and csi[po:po + 4] == b"DWAR", "Missing DWAR payload in vector glyph CSI"
    _, dlen = struct.unpack_from("<II", csi, po + 4)
    raw = csi[po + 12:po + 12 + dlen]
    assert raw[:4] == b"BVG ", f"Expected BVG magic, got {raw[:8]!r}"
    return raw


def extract_from_car(car_path: Path, wanted: set):
    reader = BOMReader(car_path.read_bytes())
    kf = reader.read_block(reader.vars["KEYFORMAT"])
    ktag, _, kcnt = struct.unpack_from("<4sII", kf, 0)
    assert ktag == b"tmfk"
    kattrs = list(struct.unpack_from(f"<{kcnt}I", kf, 12))
    id_pos = kattrs.index(17)
    wt_pos = kattrs.index(26)
    sz_pos = kattrs.index(27)
    dir_pos = kattrs.index(4) if 4 in kattrs else -1
    loc_pos = kattrs.index(10) if 10 in kattrs else -1

    id_to_name = {}
    for k, v in reader.walk_tree("FACETKEYS")["items"]:
        name = k.decode("utf-8", "replace").rstrip("\x00")
        if name in wanted:
            _, _, nattr = struct.unpack_from("<HHH", v, 0)
            attrs = dict(struct.unpack_from("<HH", v, 6 + 4 * i) for i in range(nattr))
            rid = attrs.get(17)
            if rid is not None:
                id_to_name[rid] = name

    found = {}
    for k, v in reader.walk_tree("RENDITIONS")["items"]:
        vals = struct.unpack_from(f"<{kcnt}H", k, 0)
        rid = vals[id_pos]
        if rid not in id_to_name:
            continue
        if len(v) < 184 or v[:4] != b"ISTC":
            continue
        _, _, _, _, _, pf = struct.unpack_from("<IIIIII", v, 4)
        if struct.pack("<I", pf)[::-1] != b"SVG ":
            continue
        # Prefer LTR (dir=0 or dir=5) & default locale (loc=0); skip RTL (dir=4)
        if dir_pos >= 0 and vals[dir_pos] not in (0, 5):
            continue
        if loc_pos >= 0 and vals[loc_pos] != 0:
            continue
        wt = vals[wt_pos]
        sz = vals[sz_pos]
        if wt not in (1, 4, 9):
            continue
        name = id_to_name[rid]
        bvg = extract_bvg_from_csi(v)
        slot = found.setdefault(name, {})
        # Prefer size=1 (canonical master template) if multiple sizes exist
        if wt not in slot or sz == 1:
            slot[wt] = (bvg, v)
    return found


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    # Clean legacy .car slices if present
    for old_car in ("iOS27GlyphsPublic.car", "iOS27GlyphsPrivate.car"):
        p = OUT_DIR / old_car
        if p.exists():
            p.unlink()

    pub = extract_from_car(SF_ROOT / "CoreGlyphs.bundle/Assets.car", set(TARGET_SYMBOLS))
    rem = set(TARGET_SYMBOLS) - set(pub.keys())
    priv = extract_from_car(SF_ROOT / "CoreGlyphsPrivate.bundle/Assets.car", rem)

    merged = {}
    merged.update(pub)
    merged.update(priv)
    missing = sorted(set(TARGET_SYMBOLS) - set(merged.keys()))
    assert not missing, f"Missing symbols: {missing}"

    pack = bytearray()
    symbols_meta = {}
    for sym in sorted(merged.keys()):
        weights = merged[sym]
        assert 4 in weights, f"{sym} missing Regular(4) master"
        entry = {}
        for wt_key, wt_num in (("ultralight", 1), ("regular", 4), ("black", 9)):
            if wt_num not in weights:
                continue
            bvg, csi = weights[wt_num]
            bvg_off = len(pack)
            pack.extend(bvg)
            csi_off = len(pack)
            pack.extend(csi)
            entry[wt_key] = {
                "bvg_off": bvg_off,
                "bvg_len": len(bvg),
                "csi_off": csi_off,
                "csi_len": len(csi),
            }
        symbols_meta[sym] = entry

    pack_bytes = bytes(pack)
    pack_path = OUT_DIR / "glyphs_bvg.bin"
    pack_path.write_bytes(pack_bytes)

    manifest = {
        "source_firmware": "iPhone16,2_27.3_24C5058a",
        "sfsymbols_release": "2026.3 (iOS 27.3)",
        "pack_file": pack_path.name,
        "pack_size": len(pack_bytes),
        "pack_sha256": hashlib.sha256(pack_bytes).hexdigest(),
        "public_count": len(pub),
        "private_count": len(priv),
        "total_symbols": len(symbols_meta),
        "missing": missing,
        "aliases": ALIASES,
        "symbols": symbols_meta,
    }
    (OUT_DIR / "symbols_manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"PACKED_27_BVG total={len(symbols_meta)} (pub={len(pub)}, priv={len(priv)}) pack_size={len(pack_bytes)}B missing={missing}")


if __name__ == "__main__":
    main()
