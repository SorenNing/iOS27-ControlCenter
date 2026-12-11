#!/usr/bin/env python3
"""Verify final 2.0.23 deb bytes, Mach-O architectures, postinst, zero C18, zero CPU module, Chinese-only locales, icon-free, and macOS strict signatures."""
import hashlib
import json
import platform
import plistlib
import struct
import subprocess
import tempfile
from pathlib import Path

from package import (
    BASELINES,
    CONFLICT_PACKAGE_IDS,
    PACKAGE_ID,
    PACKAGE_NAME,
    ROOT,
    VERSION,
    archive,
    control_version,
    deb_members,
    is_non_chinese_lproj,
)
from patch_macho_c27 import FORBIDDEN_C18_RE, is_macho
from retained_modules import verify_retained_entries
from sileo_icon import verify as verify_sileo_icon
from test_settings import verify_settings_entries


def verify():
    assert platform.system() == "Darwin", "Run final codesign verification on macOS"
    reports = []
    with tempfile.TemporaryDirectory(prefix="c27-final-signatures-") as temporary:
        for arch, prefix, _ in BASELINES:
            path = ROOT / "dist" / f"{PACKAGE_ID}_{VERSION}_iphoneos-{arch}.deb"
            raw = path.read_bytes()
            members = deb_members(raw)
            data = archive(next(v for k, v in members.items() if k.startswith("data.tar")))
            control = archive(next(v for k, v in members.items() if k.startswith("control.tar")))
            retained = verify_retained_entries(data, prefix)
            settings = verify_settings_entries(data, prefix, require_adapter=True)
            metadata = control["control"][1]
            assert "postinst" in control and (control["postinst"][0].mode & 0o111) == 0o111, "Missing executable postinst"
            assert b"com.ning.ios27.controlcenter27.plist" in control["postinst"][1]
            icon_report = verify_sileo_icon(data, prefix, metadata)

            assert f"Architecture: iphoneos-{arch}".encode() in metadata
            assert control_version(metadata) == VERSION.encode()
            fields = dict(line.split(b":", 1) for line in metadata.splitlines() if b":" in line)
            assert fields[b"Package"].strip() == PACKAGE_ID.encode()
            assert fields[b"Author"].strip() == fields[b"Maintainer"].strip() == b"Ning"
            assert fields[b"Name"].strip() == PACKAGE_NAME.encode()
            for field in (b"Conflicts", b"Replaces"):
                for cid in CONFLICT_PACKAGE_IDS:
                    assert cid.encode() in fields[field], (field, cid)

            # Verify zero C18, zero CPU module, Chinese-only lproj, zero .eps/.ai across entire deb payload
            for name, (info, content) in data.items():
                assert not FORBIDDEN_C18_RE.search(name.encode("utf-8")), f"Forbidden C18 path: {name}"
                assert "cpumagic" not in name.lower(), f"Deleted CPU module leaked: {name}"
                assert not is_non_chinese_lproj(name), f"Non-Chinese lproj: {name}"
                if info.isfile():
                    assert not name.lower().endswith((".eps", ".ai")), f"Unused design source: {name}"
                    if content and not is_macho(content):
                        assert not FORBIDDEN_C18_RE.findall(content), f"Forbidden C18 in {name}"

            app_sup = prefix + "Library/Application Support/ControlCenter27/"
            # Verify Strings.plist is Chinese-only
            strings_plist = plistlib.loads(data[app_sup + "AVControls27.bundle/Strings.plist"][1])
            assert strings_plist and all(str(k).lower().startswith("zh") for k in strings_plist), list(strings_plist.keys())

            # Verify all 4 layers of iOS 27.3 assets
            pkg27_manifest = json.loads((ROOT / "Resources/Packages27/manifest.json").read_text(encoding="utf-8"))
            for ca_name, meta in pkg27_manifest["packages"].items():
                for rel, sha in meta["files"].items():
                    if rel.lower().endswith((".eps", ".ai")):
                        continue
                    key = app_sup + "Packages/" + ca_name + "/" + rel
                    assert key in data and hashlib.sha256(data[key][1]).hexdigest() == sha, key
            for fn in ("moduleFill.visualstyleset", "moduleStroke.visualstyleset"):
                key = app_sup + "Materials.bundle/" + fn
                assert data[key][1] == (ROOT / "Resources/Materials27" / fn).read_bytes(), key
            specs = json.loads((ROOT / "Resources/Glyphs27/baseline_symbols_spec.json").read_text(encoding="utf-8"))
            assert len(specs) == 65
            for item in specs:
                rel = item["rel_path"]
                key = app_sup + "Symbols/" + rel
                expected = (ROOT / "build/Glyphs27Out/SymbolsReplacement" / rel).read_bytes()
                assert data[key][1] == expected, key

            sym27_idx_key = app_sup + "Symbols27/index.json"
            assert sym27_idx_key in data
            sym27_idx = json.loads(data[sym27_idx_key][1].decode("utf-8"))
            assert sym27_idx["count"] >= 360
            assert sym27_idx.get("pack") == "glyphs27.a4" and sym27_idx.get("bits") == 4, sym27_idx
            pack_key = app_sup + "Symbols27/glyphs27.a4"
            pack_bytes = data[pack_key][1]
            assert len(pack_bytes) == sym27_idx.get("packSize")
            for sym, meta in sym27_idx["symbols"].items():
                for field in ("reg", "bold"):
                    rec = meta.get(field)
                    assert isinstance(rec, list) and len(rec) == 3, (sym, field, rec)
                    off, w, h = rec
                    nbytes = (w * h + 1) // 2
                    assert w > 0 and h > 0 and off >= 0 and off + nbytes <= len(pack_bytes), (sym, field, rec)
                    assert any(pack_bytes[off:off + nbytes]), (sym, field, "empty alpha")

            folder = prefix + "Library/MobileSubstrate/DynamicLibraries/"
            companion = data[folder + "C27ConnectivityFive.dylib"][1]
            for filename in ("GlassPlatter-LICENSE", "GlassPlatter-NOTICE"):
                assert data[prefix + "usr/share/doc/" + PACKAGE_ID + "/" + filename][1] == (ROOT / filename).read_bytes()
            for recipe_name in ("c27LightBackdrop.materialrecipe", "c27DarkBackdrop.materialrecipe"):
                backdrop_recipe = app_sup + "Materials.bundle/" + recipe_name
                raw_recipe = data[backdrop_recipe][1]
                assert raw_recipe.startswith(b"bplist00"), recipe_name
                assert plistlib.loads(raw_recipe) == plistlib.loads((ROOT / "Resources" / recipe_name).read_bytes())

            # Verify zero custom fluid spring / stretch classes or Apple fluid behavior symbols in C27ConnectivityFive.dylib
            # (Do NOT forbid UIKit protocol selectors like scrollViewDidScroll: which UICollectionViewDelegateFlowLayout emits in protocol metadata.)
            for forbidden in (
                b"C27Exp27StretchState",
                b"C27ExpEvalStretch27",
                b"SBFFluidBehaviorSettings",
                b"C27ExpScrollState",
                b"C27ExpPressState",
                b"C27ExpSliderState",
                b"cc27.fluidSettle",
                b"C27PowerRequest",
                b"C27PowerPresenterHook",
                b"C27PowerSafe",
            ):
                assert forbidden not in companion, f"Forbidden token {forbidden!r} in C27ConnectivityFive.dylib"
            for required in (
                b"C27GlassView",
                b"C27GlassRefreshModules",
                b"ControlCenterModuleBackground",
                b"C27SliderColorLease",
                b"C27Symbols27Install",
                b"Symbols27",
                b"C27IOS27ExperienceInstall",
                b"C27PageControl",
                b"C27ExpHeaderState",
                b"C27ExpPillState",
                b"C27ExpResizeState",
                b"C27FastExpandDelegate",
                b"handleFastExpand:",
                b"activationStyleForClickPresentationInteraction:",
                b"c27SyncBackdropActive",
                b"glassBackdropSuspended",
                b"setGlassBackdropSuspended:",
                b"reconcileNativeClockWithSource:",
                b"settleTransitionRimEarly",
                b"_transitionShadowLayer",
                b"_transitionShadeLayer",
                b"_transitionShadeInnerLayer",
                b"_transitionRimGroup",
                b"_transitionTailGlowLayer",
                b"_transitionInnerGlowLayer",
            ):
                assert required in companion, f"Required token {required!r} missing from C27ConnectivityFive.dylib"

            adapter = data[folder + "C27FourSettings.dylib"][1]
            for token in (b"C27PRootListController", b"C27PHeaderView", b"openDeveloper:", b"savePreset:", b"importPreset:", b"showLogs:"):
                assert token not in adapter
            for token in (b"C27EnableNativeListController", b"_identifierAtIndexPath:", b"preferenceSpecifierNamed:target:set:get:detail:cell:edit:"):
                assert token in adapter

            helper = prefix + "usr/libexec/C27PowerHelper"
            core_names = [
                folder + "ControlCenter27.dylib",
                folder + "ControlCenter27Settings.dylib",
                folder + "ControlCenter27Modules.dylib",
                folder + "C27ConnectivityFive.dylib",
                folder + "C27FourSettings.dylib",
                helper,
            ]
            # Verify ALL Mach-O files:
            # - RootHide (arm64e): thin single-slice arm64e (0x80000002)
            # - Rootless (arm64): Fat (arm64 0x0 + arm64e 0x80000002) on all binaries (except single-slice CCSIMTool/CCSwitchDataModule)
            all_machos = [n for n, (i, c) in sorted(data.items()) if i.isfile() and c and is_macho(c)]
            assert len(all_machos) >= 28, f"Expected >=28 Mach-O binaries, got {len(all_machos)}"
            programs = []
            for index, name in enumerate(all_machos):
                content = data[name][1]
                head = content[:4]
                if head == b"\xcf\xfa\xed\xfe":
                    slices = [content]
                else:
                    assert head in (b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"), (name, head.hex())
                    endian = ">" if head == b"\xca\xfe\xba\xbe" else "<"
                    nfat = struct.unpack_from(endian + "I", content, 4)[0]
                    slices = []
                    for si in range(nfat):
                        _, _, off, sz, _ = struct.unpack_from(endian + "IIIII", content, 8 + si * 20)
                        slices.append(content[off:off + sz])
                subtypes = []
                for sl in slices:
                    magic, cpu, sub = struct.unpack_from("<3I", sl, 0)
                    assert magic == 0xFEEDFACF and cpu == 0x100000C, (name, hex(magic), hex(cpu))
                    subtypes.append(sub)
                    ncmds = struct.unpack_from("<I", sl, 16)[0]
                    pos, cs_off = 32, len(sl)
                    for _ in range(ncmds):
                        cmd, cmdsize = struct.unpack_from("<II", sl, pos)
                        if cmd == 0x1D:
                            cs_off = struct.unpack_from("<I", sl, pos + 8)[0]
                        pos += cmdsize
                    assert not FORBIDDEN_C18_RE.findall(sl[:cs_off]), f"C18 leaked in Mach-O {name}"
                if arch == "arm64e" and Path(name).name not in ("CCSIMTool", "CCSwitchDataModule"):
                    assert subtypes == [0x80000002], f"Wrong arm64e arch for {name}: {[hex(s) for s in subtypes]}"
                if arch == "arm64" and Path(name).name not in ("CCSIMTool", "CCSwitchDataModule"):
                    assert 0 in subtypes and 0x80000002 in subtypes, f"Rootless {name} must be Fat arm64+arm64e, got {[hex(s) for s in subtypes]}"
                out = Path(temporary) / f"{arch}-{index:02d}-{Path(name).name}"
                out.write_bytes(content)
                subprocess.run(["codesign", "--verify", "--strict", "--verbose=2", str(out)], check=True)
                if name == helper:
                    entitlements = subprocess.run(["codesign", "-d", "--entitlements", ":-", str(out)], check=True, capture_output=True).stdout
                    actual = plistlib.loads(entitlements)
                    expected = plistlib.loads((ROOT / "Resources/C27PowerHelper.entitlements").read_bytes())
                    assert all(actual.get(k) == v for k, v in expected.items()), "Missing power helper entitlement"
                if name in core_names:
                    programs.append({
                        "name": name,
                        "sha256": hashlib.sha256(content).hexdigest(),
                        "subtypes": [hex(s) for s in subtypes],
                        "codesign_strict": True,
                    })

            report = {
                "file": path.name,
                "bytes": len(raw),
                "sha256": hashlib.sha256(raw).hexdigest(),
                "arch": arch,
                "total_machos_verified": len(all_machos),
                "programs": programs,
                "retained_modules": retained,
                "enable_only_settings": settings,
                "sileo_icon": icon_report,
                "zero_c18_verified": True,
                "chinese_only_verified": True,
                "device_tested": False,
            }
            reports.append(report)
            print("FINAL_PACKAGE_VERIFIED", json.dumps(report), flush=True)

    (ROOT / "build/package-validation.json").write_text(json.dumps(reports, indent=2) + "\n", encoding="utf-8")
    (ROOT / "build/retained-seven-validation.json").write_text(
        json.dumps([{"arch": r["arch"], **r["retained_modules"]} for r in reports], indent=2) + "\n",
        encoding="utf-8",
    )


if __name__ == "__main__":
    verify()
