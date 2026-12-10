#!/usr/bin/env python3
"""Patch all baseline prebuilt Mach-O binaries C18 -> C27, thin to single arch, and strictly re-sign on macOS."""
import hashlib
import json
import platform
import struct
from pathlib import Path
from package import ROOT, BASELINES, archive, deb_members, should_drop_baseline_entry
from patch_macho_c27 import (
    FORBIDDEN_C18_RE,
    codesign_macho_macos,
    extract_entitlements_xml,
    is_macho,
    patch_ascii_bytes,
    patch_macho_c27,
    patch_text,
    thin_macho_for_arch,
)


def iter_macho_slices(blob: bytes):
    head = blob[:4]
    if head == b"\xcf\xfa\xed\xfe":
        yield blob
        return
    assert head in (b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"), f"Unexpected Mach-O magic {head.hex()}"
    endian = ">" if head == b"\xca\xfe\xba\xbe" else "<"
    nfat = struct.unpack_from(endian + "I", blob, 4)[0]
    for i in range(nfat):
        _, _, off, sz, _ = struct.unpack_from(endian + "IIIII", blob, 8 + i * 20)
        yield blob[off:off + sz]


def prepare():
    assert platform.system() == "Darwin", "prepare_core.py must run on macOS"
    out_dir = ROOT / "build/prepared-macho"
    out_dir.mkdir(parents=True, exist_ok=True)
    reports = []
    for arch, prefix, digest in BASELINES:
        raw = (ROOT / f"Vendor/baseline-{arch}.deb").read_bytes()
        assert hashlib.sha256(raw).hexdigest() == digest, f"Wrong baseline digest for {arch}"
        members = deb_members(raw)
        data = archive(next(v for k, v in members.items() if k.startswith("data.tar")))
        arch_dir = out_dir / arch
        arch_dir.mkdir(parents=True, exist_ok=True)
        idx = 0
        for orig_name, (info, content) in sorted(data.items()):
            if not info.isfile() or not content or should_drop_baseline_entry(orig_name):
                continue
            if not is_macho(content):
                continue
            new_name = patch_text(orig_name)
            ent = extract_entitlements_xml(content)
            if ent is not None:
                ent = patch_ascii_bytes(ent)
            patched, was_patched = patch_macho_c27(content)
            # RootHide (arm64e) runs exclusively on arm64e -> thin to single arm64e slice.
            # Rootless (arm64) must keep Fat (arm64 + arm64e) so both A11 (palera1n)
            # and A12+ (Dopamine, where SpringBoard runs arm64e) load natively.
            if arch == "arm64e":
                prepared_blob, was_thinned = thin_macho_for_arch(patched, arch)
            else:
                prepared_blob, was_thinned = patched, False
            base_id = Path(new_name).name
            # Clean identifier (never leak old C18/ControlCenter18 identifier into LC_CODE_SIGNATURE)
            signed = codesign_macho_macos(prepared_blob, base_id, entitlements_xml=ent)
            assert not FORBIDDEN_C18_RE.search(base_id.encode()), base_id
            if ent is not None:
                assert not FORBIDDEN_C18_RE.search(ent), f"Leftover C18 in entitlements of {new_name}"
            # Verify every slice has valid ARM64/ARM64E header and zero C18 before LC_CODE_SIGNATURE
            subtypes = []
            for sl in iter_macho_slices(signed):
                magic, cpu, sub = struct.unpack_from("<3I", sl, 0)
                assert magic == 0xFEEDFACF and cpu == 0x100000C, (new_name, hex(magic), hex(cpu))
                subtypes.append(sub)
                ncmds = struct.unpack_from("<I", sl, 16)[0]
                pos = 32
                cs_off = len(sl)
                for _ in range(ncmds):
                    cmd, cmdsize = struct.unpack_from("<II", sl, pos)
                    if cmd == 0x1D:
                        cs_off = struct.unpack_from("<I", sl, pos + 8)[0]
                    pos += cmdsize
                leftover = FORBIDDEN_C18_RE.findall(sl[:cs_off])
                assert not leftover, f"Leftover C18 in signed {new_name}: {leftover[:5]}"
            if arch == "arm64e" and Path(new_name).name not in ("CCSIMTool", "CCSwitchDataModule"):
                assert subtypes == [0x80000002], f"Wrong arm64e subtype for {new_name}: {[hex(s) for s in subtypes]}"
            rel_out = f"prepared-macho/{arch}/{idx:02d}-{base_id}"
            (ROOT / "build" / rel_out).write_bytes(signed)
            idx += 1
            reports.append({
                "arch": arch,
                "orig_name": orig_name,
                "new_name": new_name,
                "file": rel_out,
                "original_bytes": len(content),
                "final_bytes": len(signed),
                "subtypes": [hex(s) for s in subtypes],
                "patched_c27": was_patched,
                "thinned": was_thinned,
                "has_entitlements": ent is not None,
                "signed_sha256": hashlib.sha256(signed).hexdigest(),
                "macos_codesign_strict": True,
            })
    (ROOT / "build/core-signing.json").write_text(json.dumps(reports, indent=2) + "\n", encoding="utf-8")
    print(f"PREPARED_ALL_C27_MACHOS count={len(reports)}", flush=True)


if __name__ == "__main__":
    prepare()
