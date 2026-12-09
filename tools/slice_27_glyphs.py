#!/usr/bin/env python3
"""Extract iOS 27.3 (24C5058a) Control Center SF Symbols 8 from CoreGlyphs.bundle
& CoreGlyphsPrivate.bundle, decode Apple BVG v1 payloads into verified standard
XML SVG documents (regular + black, plus hierarchical primary/secondary layers),
and pack them into Resources/Glyphs27/glyphs_svg.bin + symbols_manifest.json."""
import hashlib
import json
import struct
import xml.etree.ElementTree as ET
from pathlib import Path

from bvg_to_svg import bvg_to_svg

ROOT = Path(__file__).resolve().parents[1]
SF_ROOT = Path("/var/minis/shared/ios27-controlcenter-extracted/rootfs-files/24C5058a__iPhone16,2/System/Library/PrivateFrameworks/SFSymbols.framework")
OUT_DIR = ROOT / "Resources/Glyphs27"

TARGET_SYMBOLS = sorted({
    # CC27 Symbols/Controls & root Symbols PNGs
    "alarm",
    "alarm.fill",
    "appletvremote.gen4",
    "appletvremote.gen4.fill",
    "applewatch",
    "applewatch.radiowaves.left.and.right",
    "applewatch.slash",
    "calculator",
    "calculator.fill",
    "camera",
    "camera.fill",
    "camera.macro",
    "cellularbars",
    "lock.circle.dotted",
    "music.square.stack.fill",
    "network.connected.to.line.below.fill",
    "personalhotspot",
    "personalhotspot.circle",
    "personalhotspot.circle.fill",
    "personalhotspot.slash",
    "plus.magnifyingglass",
    "qrcode",
    "qrcode.viewfinder",
    "stopwatch",
    "stopwatch.fill",
    "wallet.bifold.fill",
    "wallet.fill",
    "wallet.pass.fill",
    "waveform",
    # Connectivity & wireless (full on/off/slash/fill pairs)
    "airplane",
    "airdrop",
    "antenna.radiowaves.left.and.right",
    "antenna.radiowaves.left.and.right.slash",
    "app.connected.to.app.below.fill",
    "bluetooth",
    "bluetooth.slash",
    "dot.radiowaves.left.and.right",
    "network",
    "network.slash",
    "satellite.fill",
    "satellite.slash.fill",
    "satellite.wave.2",
    "satellite.wave.2.fill",
    "wifi",
    "wifi.badge.lock",
    "wifi.circle",
    "wifi.circle.fill",
    "wifi.exclamationmark",
    "wifi.slash",
    "lock.shield",
    "lock.shield.fill",
    "key",
    "key.fill",
    "simcard",
    "simcard.2",
    "simcard.fill",
    "simcard.2.fill",
    "square.grid.2x2",
    "square.grid.2x2.fill",
    "circle.grid.2x2",
    "circle.grid.2x2.fill",
    "circle.grid.cross.fill",
    # Core Control Center toggles & sliders (full on/off states)
    "bell",
    "bell.fill",
    "bell.slash",
    "bell.slash.fill",
    "flashlight.off.circle",
    "flashlight.off.fill",
    "flashlight.on.circle",
    "flashlight.on.fill",
    "flashlight.slash",
    "lock",
    "lock.fill",
    "lock.open",
    "lock.open.fill",
    "lock.open.rotation",
    "lock.rotation",
    "lock.slash",
    "lock.slash.fill",
    "moon",
    "moon.fill",
    "moon.stars",
    "moon.stars.fill",
    "sun.horizon.fill",
    "sun.max",
    "sun.max.fill",
    "sun.min",
    "sun.min.fill",
    "light.max",
    "light.min",
    "speaker",
    "speaker.fill",
    "speaker.minus.fill",
    "speaker.plus.fill",
    "speaker.slash",
    "speaker.slash.fill",
    "speaker.wave.1",
    "speaker.wave.1.fill",
    "speaker.wave.2",
    "speaker.wave.2.fill",
    "speaker.wave.3",
    "speaker.wave.3.fill",
    "battery.0percent",
    "battery.5percent",
    "battery.25percent",
    "battery.50percent",
    "battery.75percent",
    "battery.100percent",
    "battery.100percent.bolt",
    "record.circle",
    "record.circle.fill",
    "timer",
    "display",
    "display.2",
    "rectangle.3.group",
    "rectangle.on.rectangle",
    "rectangle.on.rectangle.slash",
    "circle.lefthalf.filled",
    "circle.lefthalf.striped.horizontal.inverse",
    "circle.righthalf.filled",
    "circle.righthalf.filled.inverse",
    "sparkles",
    # Utility / media / gallery / chrome / page rail / audio / home / hearing
    "plus",
    "plus.bubble.tapback",
    "plus.bubble.tapback.fill",
    "plus.circle.fill",
    "minus",
    "power",
    "xmark",
    "checkmark",
    "checkmark.circle",
    "checkmark.circle.fill",
    "ellipsis",
    "ellipsis.circle",
    "ellipsis.circle.fill",
    "exclamationmark.circle",
    "exclamationmark.circle.fill",
    "exclamationmark.triangle.fill",
    "chevron.down",
    "chevron.down.circle.fill",
    "chevron.forward",
    "chevron.right",
    "chevron.up.chevron.down",
    "circle",
    "circle.fill",
    "circlebadge",
    "circlebadge.fill",
    "heart",
    "heart.fill",
    "music",
    "music.note",
    "music.note.house.fill",
    "music.quarternote.3",
    "house",
    "house.fill",
    "play",
    "play.fill",
    "pause",
    "pause.fill",
    "stop",
    "stop.fill",
    "forward",
    "forward.fill",
    "backward",
    "backward.fill",
    "airplay.audio",
    "airplay.video",
    "headphones",
    "headphones.dots",
    "hifispeaker",
    "hifispeaker.fill",
    "hifispeaker.2",
    "hifispeaker.2.fill",
    "homepod",
    "homepod.fill",
    "homepod.2",
    "homepod.2.fill",
    "airpods",
    "airpods.gen3",
    "airpods.gen4",
    "airpods.max",
    "airpods.pro",
    "beats.earphones",
    "beats.fitpro",
    "beats.headphones",
    "beats.pill.fill",
    "beats.powerbeats3",
    "beats.powerbeats.pro",
    "beats.solobuds",
    "beats.studiobuds",
    "appletv",
    "appletv.fill",
    "ipad",
    "iphone",
    "iphone.radiowaves.left.and.right",
    "macbook",
    "tv",
    "tv.fill",
    "tv.and.hifispeaker.fill",
    "tv.and.mediabox",
    "vision.pro",
    "vision.pro.fill",
    "ear",
    "ear.fill",
    "ear.badge.waveform",
    "ear.badge.checkmark.dots",
    "ear.trianglebadge.exclamationmark.dots",
    "hearingdevice.and.signal.meter",
    "hearingdevice.ear",
    "hand.raised",
    "hand.raised.fill",
    "hand.point.up.left",
    "hand.point.up.left.fill",
    "textformat.size",
    "figure.mind.and.body",
    "figure.walk.motion",
    "motion.cues",
    "motion.cues.and.car",
    "motion.cues.slash",
    "accessibility",
    "accessibility.fill",
    "apple.haptics.and.exclamationmark.triangle",
    "apple.haptics.and.music.note",
    "apple.haptics.and.music.note.slash",
    "apple.mindfulness",
    "microphone",
    "microphone.fill",
    "microphone.slash.fill",
    "waveform.badge.magnifyingglass",
    "waveform.badge.microphone",
    "waveform.path.ecg",
    "wave.3.right",
    "video",
    "video.fill",
    "video.slash",
    "video.slash.fill",
    "magnifyingglass",
    "barcode.viewfinder",
    "viewfinder",
    "creditcard",
    "creditcard.fill",
    "text.pad.header",
    "square.and.pencil",
    "square.and.arrow.down.badge.clock",
    "square.on.square",
    "square.2.layers.3d",
    "square.3.layers.3d.top.filled",
    "square.dashed",
    "square.stack.3d.up",
    "square.stack.3d.up.fill",
    "squares.leading.rectangle",
    "questionmark.square.dashed",
    "switch.2",
    "slider.horizontal.3",
    "slider.horizontal.below.waveform",
    "puzzlepiece.extension",
    "puzzlepiece.extension.fill",
    "globe",
    "translate",
    "command",
    "shazam.logo",
    "shazam.logo.fill",
    "bolt",
    "bolt.badge.clock",
    "bolt.fill",
    "bolt.slash",
    "bolt.slash.fill",
    "eye",
    "eye.fill",
    "eye.slash",
    "eye.slash.fill",
    "bed.double",
    "bed.double.fill",
    "car",
    "car.fill",
    "figure.run",
    "gamecontroller",
    "gamecontroller.fill",
    "book",
    "book.fill",
    "book.closed",
    "book.closed.fill",
    "person",
    "person.fill",
    "person.2",
    "person.2.fill",
    "person.circle",
    "person.circle.fill",
    "person.fill.viewfinder",
    "person.lanyardcard.fill",
    "person.wave.2.fill",
    "briefcase",
    "briefcase.fill",
    "lightbulb",
    "lightbulb.fill",
    "lightbulb.slash",
    "lightbulb.slash.fill",
    "lightswitch.off",
    "lightswitch.on",
    "fan",
    "fan.fill",
    "fan.slash",
    "fan.slash.fill",
    "apple.homekit",
    "poweroutlet.type.b.fill",
    "poweroutlet.type.c.fill",
    "poweroutlet.type.f.fill",
    "poweroutlet.type.g.fill",
    "powerplug",
    "powerplug.fill",
    "thermometer.medium",
    "captions.bubble",
    "captions.bubble.fill",
    "character.bubble",
    "character.bubble.fill",
    "text.bubble",
    "text.bubble.fill",
    "arrow.clockwise",
    "arrow.counterclockwise",
    "clock",
    "clock.fill",
    "cube.fill",
    "dot.scope",
    "drop",
    "drop.fill",
    "folder",
    "folder.fill",
    "gear",
    "gearshape",
    "gearshape.fill",
    "keyboard",
    "keyboard.fill",
    "leaf",
    "leaf.fill",
    "level",
    "line.3.horizontal.decrease",
    "link",
    "list.bullet",
    "livephoto",
    "livephoto.slash",
    "location",
    "location.fill",
    "location.slash",
    "location.slash.fill",
    "map",
    "map.fill",
    "message",
    "message.fill",
    "phone",
    "phone.fill",
    "phone.down.fill",
    "photo.on.rectangle.angled",
    "pin",
    "pin.fill",
    "pin.slash",
    "pin.slash.fill",
    "printer.fill",
    "radio",
    "rocket.fill",
    "safari",
    "safari.fill",
    "scope",
    "shareplay",
    "shareplay.slash",
    "star",
    "star.fill",
    "tag",
    "tag.fill",
})

ALIASES = {
    "airplayaudio": "airplay.audio",
    "airplayvideo": "airplay.video",
    "airpodsmax": "airpods.max",
    "airpodspro": "airpods.pro",
    "beats.powerbeatspro": "beats.powerbeats.pro",
    "doc.text.viewfinder": "viewfinder",
    "ear.and.waveform": "ear.badge.waveform",
    "fanblades": "fan",
    "fanblades.fill": "fan.fill",
    "fanblades.slash": "fan.slash",
    "fanblades.slash.fill": "fan.slash.fill",
    "homekit": "apple.homekit",
    "homepodmini": "homepod",
    "homepodmini.fill": "homepod.fill",
    "homepodmini.2": "homepod.2",
    "homepodmini.2.fill": "homepod.2.fill",
    "mic": "microphone",
    "mic.fill": "microphone.fill",
    "mic.slash": "microphone.slash.fill",
    "mic.slash.fill": "microphone.slash.fill",
    "note.text": "text.pad.header",
    "square.3.stack.3d.top.fill": "square.3.layers.3d.top.filled",
    "waveform.and.magnifyingglass": "waveform.badge.magnifyingglass",
    "waveform.and.mic": "waveform.badge.microphone",
    "waveform.badge.mic": "waveform.badge.microphone",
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
        if dir_pos >= 0 and vals[dir_pos] not in (0, 5):
            continue
        if loc_pos >= 0 and vals[loc_pos] != 0:
            continue
        wt = vals[wt_pos]
        sz = vals[sz_pos]
        if wt not in (4, 9):
            continue
        name = id_to_name[rid]
        bvg = extract_bvg_from_csi(v)
        slot = found.setdefault(name, {})
        if wt not in slot or sz == 1:
            slot[wt] = bvg
    return found


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for old_f in ("iOS27GlyphsPublic.car", "iOS27GlyphsPrivate.car", "glyphs_bvg.bin"):
        p = OUT_DIR / old_f
        if p.exists():
            p.unlink()

    spec = json.loads((OUT_DIR / "baseline_symbols_spec.json").read_text(encoding="utf-8"))
    hier_syms = {item["symbol"] for item in spec if item["layer_mode"] in (1, 2)}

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
    total_svgs = 0

    def append_svg(svg_str: str) -> dict:
        nonlocal total_svgs
        ET.fromstring(svg_str)  # Strict XML verification
        raw = svg_str.encode("utf-8")
        off = len(pack)
        pack.extend(raw)
        total_svgs += 1
        return {"off": off, "len": len(raw)}

    for sym in sorted(merged.keys()):
        weights = merged[sym]
        assert 4 in weights, f"{sym} missing Regular(4) master"
        entry = {}
        for wt_key, wt_num in (("regular", 4), ("black", 9)):
            if wt_num not in weights:
                continue
            bvg = weights[wt_num]
            wt_meta = {}
            svg_all, n_all = bvg_to_svg(bvg, "all")
            assert n_all > 0, f"{sym} {wt_key} 'all' has 0 shapes"
            wt_meta["all"] = append_svg(svg_all)

            if sym in hier_syms:
                svg_pri, n_pri = bvg_to_svg(bvg, "primary")
                if n_pri > 0:
                    wt_meta["primary"] = append_svg(svg_pri)
                svg_sec, n_sec = bvg_to_svg(bvg, "secondary")
                if n_sec > 0:
                    wt_meta["secondary"] = append_svg(svg_sec)
            entry[wt_key] = wt_meta
        symbols_meta[sym] = entry

    # Verify every baseline spec primary/secondary request is backed by real XML SVG
    for item in spec:
        sym = item["symbol"]
        lm = item["layer_mode"]
        wt_key = "black" if item["weight"] >= 6 and "black" in symbols_meta[sym] else "regular"
        layer_key = {0: "all", 1: "primary", 2: "secondary"}[lm]
        assert layer_key in symbols_meta[sym][wt_key], f"Missing layer {layer_key} for {item['rel_path']} ({sym})"

    pack_bytes = bytes(pack)
    pack_path = OUT_DIR / "glyphs_svg.bin"
    pack_path.write_bytes(pack_bytes)

    manifest = {
        "source_firmware": "iPhone16,2_27.3_24C5058a",
        "sfsymbols_release": "2026.3 (iOS 27.3)",
        "format": "xml-svg-v1",
        "pack_file": pack_path.name,
        "pack_size": len(pack_bytes),
        "pack_sha256": hashlib.sha256(pack_bytes).hexdigest(),
        "public_count": len(pub),
        "private_count": len(priv),
        "total_symbols": len(symbols_meta),
        "total_svg_docs": total_svgs,
        "missing": missing,
        "aliases": ALIASES,
        "symbols": symbols_meta,
    }
    (OUT_DIR / "symbols_manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"PACKED_27_SVG total={len(symbols_meta)} (pub={len(pub)}, priv={len(priv)}) svgs={total_svgs} pack_size={len(pack_bytes)}B missing={missing}")


if __name__ == "__main__":
    main()
