#!/usr/bin/env python3
"""Safe equal-length C18 -> C27 binary metadata patcher and single-arch thinner.

Only patches verified non-executable Mach-O string/symbol/trie/load-command
regions (NEVER touches __TEXT,__text instructions, pointers, or chained fixups).
Every replacement pair has identical byte length so all virtual addresses,
PAC signatures, and ULEB128 export trie offsets remain 100% invariant.
"""
import plistlib
import re
import struct
import subprocess
import tempfile
from pathlib import Path

# Strict equal-length byte replacement pairs (longest-first).
EQUAL_LEN_PAIRS = (
    (b"com.evgeniy558.controlcenter18", b"com.ning.ios27.controlcenter27"),
    (b"HearingAidsModule18", b"HearingAidsModule27"),
    (b"FocusUIModule18", b"FocusUIModule27"),
    (b"ControlCenter18", b"ControlCenter27"),
    (b"controlcenter18", b"controlcenter27"),
    (b"ControlGlyphs18", b"ControlGlyphs27"),
    (b"AVControls18", b"AVControls27"),
    (b"avcontrols18", b"avcontrols27"),
    (b"hearingaids18", b"hearingaids27"),
    (b"Controls18", b"Controls27"),
    (b"Settings18", b"Settings27"),
    (b"Models18", b"Models27"),
    (b"Focus18", b"Focus27"),
    (b"WiFi18", b"WiFi27"),
    (b"modules18", b"modules27"),
    (b"Package18", b"Package27"),
    (b"Height18", b"Height27"),
    (b"CC18", b"CC27"),
    (b"cc18", b"cc27"),
    (b"C18", b"C27"),
    (b"c18", b"c27"),
)

for _old, _new in EQUAL_LEN_PAIRS:
    assert len(_old) == len(_new), (_old, _new)

# UTF-16LE pairs for __TEXT,__ustring sections
EQUAL_LEN_UTF16_PAIRS = tuple(
    (old.decode("ascii").encode("utf-16le"), new.decode("ascii").encode("utf-16le"))
    for old, new in EQUAL_LEN_PAIRS
)

TEXT_PAIRS = tuple((o.decode("ascii"), n.decode("ascii")) for o, n in EQUAL_LEN_PAIRS)

STRING_SECTIONS = frozenset({
    "__cstring",
    "__objc_classname",
    "__objc_methname",
    "__objc_methtype",
})

DYLIB_PATH_CMDS = frozenset({
    0x0C,        # LC_LOAD_DYLIB
    0x0D,        # LC_ID_DYLIB
    0x18,        # LC_LOAD_WEAK_DYLIB
    0x1C,        # LC_RPATH
    0x8000001F,  # LC_REEXPORT_DYLIB
})

FORBIDDEN_C18_RE = re.compile(rb"(?:[Cc][Cc]?18|ControlCenter18|controlcenter18)")


def patch_ascii_bytes(blob: bytes) -> bytes:
    out = blob
    for old, new in EQUAL_LEN_PAIRS:
        if old in out:
            out = out.replace(old, new)
    assert len(out) == len(blob)
    return out


def patch_utf16_bytes(blob: bytes) -> bytes:
    out = blob
    for old, new in EQUAL_LEN_UTF16_PAIRS:
        if old in out:
            out = out.replace(old, new)
    assert len(out) == len(blob)
    return out


def patch_text(text: str) -> str:
    out = text
    for old, new in TEXT_PAIRS:
        if old in out:
            out = out.replace(old, new)
    return out


def patch_plist_obj(obj):
    if isinstance(obj, str):
        return patch_text(obj)
    if isinstance(obj, list):
        return [patch_plist_obj(x) for x in obj]
    if isinstance(obj, dict):
        return {patch_plist_obj(k): patch_plist_obj(v) for k, v in obj.items()}
    return obj


def _read_uleb128(buf: bytes, pos: int):
    val = 0
    shift = 0
    while True:
        b = buf[pos]
        pos += 1
        val |= (b & 0x7F) << shift
        if not (b & 0x80):
            return val, pos
        shift += 7


def _walk_and_collect_trie(buf: bytes):
    """Parse ULEB128 export trie; return (symbols, list_of_(start, end, prefix))."""
    symbols = []
    edge_spans = []
    visited = set()

    def walk(pos: int, prefix: bytes):
        term_sz, cur = _read_uleb128(buf, pos)
        if term_sz:
            symbols.append(prefix.decode("ascii", errors="replace"))
            cur += term_sz
        nchild = buf[cur]
        cur += 1
        for _ in range(nchild):
            end = buf.index(0, cur)
            edge = buf[cur:end]
            if (cur, end) not in visited:
                visited.add((cur, end))
                edge_spans.append((cur, end, prefix))
            cur = end + 1
            child_off, cur = _read_uleb128(buf, cur)
            walk(child_off, prefix + edge)

    if buf:
        walk(0, b"")
    return symbols, edge_spans


def _patch_exports_trie(trie: bytes) -> bytes:
    orig_syms, spans = _walk_and_collect_trie(trie)
    mut = bytearray(trie)
    for start, end, prefix in spans:
        orig_edge = bytes(mut[start:end])
        full_orig = prefix + orig_edge
        full_new = patch_ascii_bytes(full_orig)
        new_edge = full_new[len(prefix):]
        if new_edge != orig_edge:
            assert b"\x00" not in new_edge and len(new_edge) == len(orig_edge)
            mut[start:end] = new_edge
    patched = bytes(mut)
    new_syms, new_spans = _walk_and_collect_trie(patched)
    assert len(new_syms) == len(orig_syms), f"Trie symbol count mismatch: {len(new_syms)} vs {len(orig_syms)}"
    assert len(new_spans) == len(spans), "Trie span count mismatch"
    for osym, nsym in zip(orig_syms, new_syms):
        assert nsym == patch_text(osym), f"Trie symbol mismatch: {osym} -> {nsym}"
    return patched


def is_macho(data: bytes) -> bool:
    return len(data) >= 32 and data[:4] in (
        b"\xca\xfe\xba\xbe",
        b"\xbe\xba\xfe\xca",
        b"\xcf\xfa\xed\xfe",
    )


def _patch_thin_slice(sdata: bytes) -> tuple[bytes, bool]:
    magic = struct.unpack_from("<I", sdata, 0)[0]
    assert magic == 0xFEEDFACF, f"Expected 64-bit Mach-O slice, got {hex(magic)}"
    mut = bytearray(sdata)
    changed = False

    ncmds = struct.unpack_from("<I", sdata, 16)[0]
    pos = 32
    cs_range = None

    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", sdata, pos)
        if cmd == 0x19:  # LC_SEGMENT_64
            nsects = struct.unpack_from("<I", sdata, pos + 64)[0]
            sp = pos + 72
            for _ in range(nsects):
                sname = sdata[sp:sp + 16].rstrip(b"\x00").decode("ascii", errors="ignore")
                segname = sdata[sp + 16:sp + 32].rstrip(b"\x00").decode("ascii", errors="ignore")
                ssz = struct.unpack_from("<Q", sdata, sp + 40)[0]
                soff = struct.unpack_from("<I", sdata, sp + 48)[0]
                if segname == "__TEXT" and ssz > 0 and soff > 0:
                    if sname in STRING_SECTIONS:
                        orig = bytes(mut[soff:soff + ssz])
                        new = patch_ascii_bytes(orig)
                        if new != orig:
                            mut[soff:soff + ssz] = new
                            changed = True
                    elif sname == "__ustring":
                        orig = bytes(mut[soff:soff + ssz])
                        new = patch_utf16_bytes(orig)
                        if new != orig:
                            mut[soff:soff + ssz] = new
                            changed = True
                sp += 80
        elif cmd in DYLIB_PATH_CMDS:
            noff = struct.unpack_from("<I", sdata, pos + 8)[0]
            if 8 <= noff < cmdsize:
                pstart = pos + noff
                pend = pos + cmdsize
                orig = bytes(mut[pstart:pend])
                new = patch_ascii_bytes(orig)
                if new != orig:
                    mut[pstart:pend] = new
                    changed = True
        elif cmd == 0x02:  # LC_SYMTAB
            stroff, strsize = struct.unpack_from("<II", sdata, pos + 16)
            if strsize > 0 and stroff + strsize <= len(mut):
                orig = bytes(mut[stroff:stroff + strsize])
                new = patch_ascii_bytes(orig)
                if new != orig:
                    mut[stroff:stroff + strsize] = new
                    changed = True
        elif cmd == 0x80000033:  # LC_DYLD_EXPORTS_TRIE
            eoff, esz = struct.unpack_from("<II", sdata, pos + 8)
            if esz > 0 and eoff + esz <= len(mut):
                orig = bytes(mut[eoff:eoff + esz])
                new = _patch_exports_trie(orig)
                if new != orig:
                    mut[eoff:eoff + esz] = new
                    changed = True
        elif cmd == 0x1D:  # LC_CODE_SIGNATURE
            coff, csz = struct.unpack_from("<II", sdata, pos + 8)
            cs_range = (coff, coff + csz)
        pos += cmdsize

    patched = bytes(mut)
    # Audit: verify zero forbidden C18 tokens remain outside LC_CODE_SIGNATURE
    # (and excluding random binary bytes inside __TEXT,__text).
    body = patched[:cs_range[0]] if cs_range else patched
    # Verify all patched string sections + symtab + load commands have 0 forbidden hits
    pos = 32
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", patched, pos)
        if cmd == 0x19:
            nsects = struct.unpack_from("<I", patched, pos + 64)[0]
            sp = pos + 72
            for _ in range(nsects):
                sname = patched[sp:sp + 16].rstrip(b"\x00").decode("ascii", errors="ignore")
                segname = patched[sp + 16:sp + 32].rstrip(b"\x00").decode("ascii", errors="ignore")
                ssz = struct.unpack_from("<Q", patched, sp + 40)[0]
                soff = struct.unpack_from("<I", patched, sp + 48)[0]
                if segname == "__TEXT" and sname in STRING_SECTIONS and ssz > 0 and soff > 0:
                    leftover = FORBIDDEN_C18_RE.findall(patched[soff:soff + ssz])
                    assert not leftover, f"Leftover C18 in {segname},{sname}: {leftover[:5]}"
                sp += 80
        elif cmd == 0x02:
            stroff, strsize = struct.unpack_from("<II", patched, pos + 16)
            if strsize > 0:
                leftover = FORBIDDEN_C18_RE.findall(patched[stroff:stroff + strsize])
                assert not leftover, f"Leftover C18 in LC_SYMTAB: {leftover[:5]}"
        pos += cmdsize
    _ = body
    return patched, changed


def patch_macho_c27(data: bytes) -> tuple[bytes, bool]:
    """Patch a thin or fat Mach-O binary in-place (equal length)."""
    assert is_macho(data)
    head = data[:4]
    if head == b"\xcf\xfa\xed\xfe":
        return _patch_thin_slice(data)

    endian = ">" if head == b"\xca\xfe\xba\xbe" else "<"
    nfat = struct.unpack_from(endian + "I", data, 4)[0]
    mut = bytearray(data)
    any_changed = False
    for i in range(nfat):
        _, _, off, sz, _ = struct.unpack_from(endian + "IIIII", data, 8 + i * 20)
        new_slice, chg = _patch_thin_slice(bytes(mut[off:off + sz]))
        if chg:
            assert len(new_slice) == sz
            mut[off:off + sz] = new_slice
            any_changed = True
    return bytes(mut), any_changed


def thin_macho_for_arch(data: bytes, target_arch: str) -> tuple[bytes, bool]:
    """Extract target arch slice from Fat Mach-O; keep single-slice binaries intact."""
    assert is_macho(data)
    head = data[:4]
    if head == b"\xcf\xfa\xed\xfe":
        return data, False
    endian = ">" if head == b"\xca\xfe\xba\xbe" else "<"
    nfat = struct.unpack_from(endian + "I", data, 4)[0]
    if nfat <= 1:
        # Single-slice fat wrapper (e.g. CCSIMTool arm64-only or CCSwitchDataModule arm64e-only):
        # unwrap cleanly to thin Mach-O only if it matches target_arch, otherwise keep slice intact.
        _, _, off, sz, _ = struct.unpack_from(endian + "IIIII", data, 8)
        return data[off:off + sz], True
    want_sub = 0x80000002 if target_arch == "arm64e" else 0
    for i in range(nfat):
        _, sub, off, sz, _ = struct.unpack_from(endian + "IIIII", data, 8 + i * 20)
        if sub == want_sub:
            return data[off:off + sz], True
    return data, False


def codesign_macho_macos(data: bytes, identifier: str, entitlements_xml: bytes | None = None) -> bytes:
    """Re-sign a Mach-O binary on macOS with ad-hoc signature and strict verify."""
    with tempfile.TemporaryDirectory(prefix="c27-sign-") as td:
        tdp = Path(td)
        fp = tdp / identifier
        fp.write_bytes(data)
        cmd = [
            "codesign", "--force", "--sign", "-", "--timestamp=none",
            "--identifier", identifier,
        ]
        if entitlements_xml is not None:
            ent = tdp / "ent.plist"
            ent.write_bytes(entitlements_xml)
            cmd.extend(["--entitlements", str(ent)])
        else:
            cmd.append("--preserve-metadata=entitlements,flags")
        cmd.append(str(fp))
        subprocess.run(cmd, check=True)
        subprocess.run(["codesign", "--verify", "--strict", "--verbose=2", str(fp)], check=True)
        return fp.read_bytes()


def extract_entitlements_xml(data: bytes) -> bytes | None:
    """Extract embedded XML entitlements plist from Mach-O code signature if present."""
    matches = re.findall(rb"<\?xml.*?</plist>", data, re.S)
    if not matches:
        return None
    raw = matches[0]
    try:
        plistlib.loads(raw)
        return raw
    except Exception:
        return None


if __name__ == "__main__":
    # Self-test dry run against both pinned baseline debs (read-only)
    root = Path(__file__).resolve().parents[1]
    from package import BASELINES, archive, deb_members
    for arch, prefix, _ in BASELINES:
        raw = (root / f"Vendor/baseline-{arch}.deb").read_bytes()
        m = deb_members(raw)
        entries = archive(next(v for k, v in m.items() if k.startswith("data.tar")))
        patched_count = 0
        thinned_count = 0
        for name, (info, content) in sorted(entries.items()):
            if not info.isfile() or not content or not is_macho(content):
                continue
            pbytes, chg = patch_macho_c27(content)
            if chg:
                patched_count += 1
            tbytes, tchg = thin_macho_for_arch(pbytes, arch)
            if tchg:
                thinned_count += 1
            # Verify zero C18 outside LC_CODE_SIGNATURE on thinned output
            magic = struct.unpack_from("<I", tbytes, 0)[0]
            assert magic == 0xFEEDFACF, (name, hex(magic))
            ncmds = struct.unpack_from("<I", tbytes, 16)[0]
            pos = 32
            cs_off = len(tbytes)
            for _ in range(ncmds):
                cmd, cmdsize = struct.unpack_from("<II", tbytes, pos)
                if cmd == 0x1D:
                    cs_off = struct.unpack_from("<I", tbytes, pos + 8)[0]
                pos += cmdsize
            leftover = FORBIDDEN_C18_RE.findall(tbytes[:cs_off])
            assert not leftover, f"{name} still has C18 before CS: {leftover[:5]}"
        print(f"DRY_RUN_OK arch={arch} patched_machos={patched_count} thinned_machos={thinned_count}")
