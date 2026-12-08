#!/usr/bin/env python3
"""Import verified iOS 27.3 (24C5058a) Control Center .ca animations and CoreMaterial style sets."""
import hashlib
import json
import os
import plistlib
import re
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RFS = Path("/var/minis/shared/ios27-controlcenter-extracted/rootfs-files/24C5058a__iPhone16,2")
PKG_OUT = ROOT / "Resources/Packages27"
MAT_OUT = ROOT / "Resources/Materials27"
REC_OUT = ROOT / "Resources/Recording"

CA_SOURCES = {
    "AnnounceNotifications.ca": RFS / "System/Library/ControlCenter/Bundles/SpokenNotificationsModule.bundle/AnnounceNotifications.ca",
    "LowPower.ca": RFS / "System/Library/ControlCenter/Bundles/LowPowerModule.bundle/LowPower.ca",
    "LowPower_IC.ca": RFS / "System/Library/ControlCenter/Bundles/LowPowerModule.bundle/LowPower_IC.ca",
    "Mirroring.ca": RFS / "System/Library/PrivateFrameworks/MediaControls.framework/Mirroring.ca",
    "Mirroring_IC.ca": RFS / "System/Library/PrivateFrameworks/MediaControls.framework/Mirroring_IC.ca",
    "Mute.ca": RFS / "System/Library/ControlCenter/Bundles/MuteModule.bundle/Mute.ca",
    "Mute_IC.ca": RFS / "System/Library/ControlCenter/Bundles/MuteModule.bundle/Mute_IC.ca",
    "OrientationLock.ca": RFS / "System/Library/ControlCenter/Bundles/OrientationLockModule.bundle/OrientationLock.ca",
    "OrientationLock_IC.ca": RFS / "System/Library/ControlCenter/Bundles/OrientationLockModule.bundle/OrientationLock_IC.ca",
    "StyleMode.ca": RFS / "System/Library/ControlCenter/Bundles/AppearanceModule.bundle/StyleMode.ca",
    "VolumeBold.ca": RFS / "System/Library/PrivateFrameworks/MediaControls.framework/VolumeBold.ca",
    "Focus-sleep_cg_02.ca": RFS / "System/Library/PrivateFrameworks/FocusUI.framework/sleep_cg_02.ca",
    "replaykit-v2.ca": RFS / "System/Library/ControlCenter/Bundles/ReplayKitModule.bundle/replaykit-recording-v3.ca",
    "replaykit-v2_IC.ca": RFS / "System/Library/ControlCenter/Bundles/ReplayKitModule.bundle/replaykit-recording-v3_IC.ca",
    "Skip.ca": RFS / "System/Library/PrivateFrameworks/MediaControls.framework/Skip.ca",
}

EXPECTED_STATES = {
    "AnnounceNotifications.ca": ["on"],
    "LowPower.ca": ["enabled"],
    "LowPower_IC.ca": ["enabled"],
    "Mirroring.ca": ["off", "on"],
    "Mirroring_IC.ca": ["off", "on"],
    "Mute.ca": ["ringer", "silent"],
    "Mute_IC.ca": ["ringer", "silent"],
    "OrientationLock.ca": ["locked", "unlocked"],
    "OrientationLock_IC.ca": ["locked", "unlocked"],
    "StyleMode.ca": ["dark", "light"],
    "VolumeBold.ca": ["full", "half", "max", "min", "mute", "off"],
    "Focus-sleep_cg_02.ca": ["OFF", "ON"],
    "replaykit-v2.ca": ["countdown", "disabled", "recording", "recording-static"],
    "replaykit-v2_IC.ca": ["countdown", "disabled", "recording", "recording-static"],
}

def sanitize_caml(text: str) -> str:
    # Strip iOS 27-only CAFilter attribute so iOS 16/17 QuartzCore loads without warning.
    return re.sub(r'\s+inputBackdropAware="[^"]*"', "", text)

def strip_backdrop_aware(obj):
    if isinstance(obj, dict):
        return {k: strip_backdrop_aware(v) for k, v in obj.items() if k != "inputBackdropAware"}
    if isinstance(obj, list):
        return [strip_backdrop_aware(x) for x in obj]
    return obj

def main():
    if PKG_OUT.exists():
        shutil.rmtree(PKG_OUT)
    PKG_OUT.mkdir(parents=True)
    if MAT_OUT.exists():
        shutil.rmtree(MAT_OUT)
    MAT_OUT.mkdir(parents=True)

    manifest = {"source_firmware": "iPhone16,2_27.3_24C5058a", "packages": {}, "materials": {}}

    for name, src in sorted(CA_SOURCES.items()):
        assert src.is_dir(), f"Missing 27.3 .ca: {src}"
        dst = PKG_OUT / name
        dst.mkdir(parents=True, exist_ok=True)
        files_meta = {}
        for root, dirs, files in os.walk(src):
            dirs.sort()
            files.sort()
            rel_root = Path(root).relative_to(src)
            for fn in files:
                sp = Path(root) / fn
                dp = dst / rel_root / fn
                dp.parent.mkdir(parents=True, exist_ok=True)
                raw = sp.read_bytes()
                if fn.endswith(".caml"):
                    cleaned = sanitize_caml(raw.decode("utf-8"))
                    if fn == "main.caml" and name in EXPECTED_STATES:
                        found = sorted(set(re.findall(r'<LKState\b[^>]*\bname="([^"]+)"', cleaned)))
                        assert found == EXPECTED_STATES[name], f"{name}: states {found} != {EXPECTED_STATES[name]}"
                    assert "inputBackdropAware" not in cleaned
                    raw = cleaned.encode("utf-8")
                dp.write_bytes(raw)
                files_meta[str((rel_root / fn).as_posix())] = hashlib.sha256(raw).hexdigest()
        manifest["packages"][name] = {
            "source": str(src.relative_to(RFS)),
            "files": files_meta,
        }

    # Sync Resources/Recording/replaykit-v2*.ca to the sanitized 27.3 v3 animations as well.
    for rname in ("replaykit-v2.ca", "replaykit-v2_IC.ca"):
        src_caml = (PKG_OUT / rname / "main.caml").read_bytes()
        dst_caml = REC_OUT / rname / "main.caml"
        dst_caml.parent.mkdir(parents=True, exist_ok=True)
        dst_caml.write_bytes(src_caml)

    # Import 27.3 CoreMaterial visual style sets (sanitized for iOS 16/17).
    cm_root = RFS / "System/Library/PrivateFrameworks/CoreMaterial.framework"
    for fn in ("moduleFill.visualstyleset", "moduleStroke.visualstyleset"):
        src = cm_root / fn
        assert src.is_file(), f"Missing 27.3 material: {src}"
        parsed = plistlib.loads(src.read_bytes())
        sanitized = strip_backdrop_aware(parsed)
        raw = plistlib.dumps(sanitized, fmt=plistlib.FMT_BINARY)
        (MAT_OUT / fn).write_bytes(raw)
        manifest["materials"][fn] = {
            "source": str(src.relative_to(RFS)),
            "sha256": hashlib.sha256(raw).hexdigest(),
            "size": len(raw),
        }

    (PKG_OUT / "manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n")
    print(f"IMPORTED_27_ASSETS packages={len(manifest['packages'])} materials={len(manifest['materials'])}")

if __name__ == "__main__":
    main()
