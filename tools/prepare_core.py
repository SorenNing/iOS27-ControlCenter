#!/usr/bin/env python3
"""Patch all baseline prebuilt Mach-O binaries C18 -> C27, thin to single arch, and strictly re-sign on macOS."""
import hashlib
import json
import platform
import struct
import subprocess
import tempfile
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
            thinned, was_thinned = thin_macho_for_arch(patched, arch)
            base_id = Path(new_name).name
            if "MobileSubstrate/DynamicLibraries/" in new_name and base_id in (
                "ControlCenter27.dylib",
                "ControlCenter27Settings.dylib",
                "ControlCenter27Modules.dylib",
                "ControlCenter27Favorite.dylib",
            ):
                plugin_name = "ControlCenter27Core.dylib" if base_id == "ControlCenter27.dylib" else base_id
                with tempfile.TemporaryDirectory(prefix="c27-rpath-") as td:
                    tmp_fp = Path(td) / plugin_name
                    tmp_fp.write_bytes(thinned)
                    cmd = ["install_name_tool", "-id", f"@loader_path/{plugin_name}"]
                    if arch == "arm64e":
                        cmd.extend([
                            "-change", "@loader_path/.jbroot/usr/lib/libroothide.dylib",
                            "@loader_path/../../../../usr/lib/libroothide.dylib",
                            "-change", "@loader_path/.jbroot/usr/lib/libsubstrate.dylib",
                            "@loader_path/../../../../usr/lib/libsubstrate.dylib",
                        ])
                    cmd.append(str(tmp_fp))
                    subprocess.run(cmd, check=True)
                    thinned = tmp_fp.read_bytes()
            # Clean identifier (never leak old C18/ControlCenter18 identifier into LC_CODE_SIGNATURE)
            signed = codesign_macho_macos(thinned, base_id, entitlements_xml=ent)
            # Verify zero C18/ControlCenter18 anywhere before LC_CODE_SIGNATURE
            ncmds = struct.unpack_from("<I", signed, 16)[0]
            pos = 32
            cs_off = len(signed)
            for _ in range(ncmds):
                cmd, cmdsize = struct.unpack_from("<II", signed, pos)
                if cmd == 0x1D:
                    cs_off = struct.unpack_from("<I", signed, pos + 8)[0]
                pos += cmdsize
            leftover = FORBIDDEN_C18_RE.findall(signed[:cs_off])
            assert not leftover, f"Leftover C18 in signed {new_name}: {leftover[:5]}"
            assert not FORBIDDEN_C18_RE.search(base_id.encode()), base_id
            if ent is not None:
                assert not FORBIDDEN_C18_RE.search(ent), f"Leftover C18 in entitlements of {new_name}"
            # Verify thin Mach-O header & subtype
            magic, cpu, sub = struct.unpack_from("<3I", signed, 0)
            assert magic == 0xFEEDFACF and cpu == 0x100000C, (new_name, hex(magic), hex(cpu))
            if Path(new_name).name not in ("CCSIMTool", "CCSwitchDataModule"):
                want_sub = 0x80000002 if arch == "arm64e" else 0
                assert sub == want_sub, f"Wrong thinned subtype for {new_name}: {hex(sub)} != {hex(want_sub)}"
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
                "subtype": hex(sub),
                "patched_c27": was_patched,
                "thinned": was_thinned,
                "has_entitlements": ent is not None,
                "signed_sha256": hashlib.sha256(signed).hexdigest(),
                "macos_codesign_strict": True,
            })
    (ROOT / "build/core-signing.json").write_text(json.dumps(reports, indent=2) + "\n", encoding="utf-8")
    print(f"PREPARED_ALL_C27_THIN_MACHOS count={len(reports)}", flush=True)


if __name__ == "__main__":
    prepare()
