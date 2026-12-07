#!/usr/bin/env python3
"""Independent verification of built iOS27-ControlCenter .deb packages (arm64 & arm64e)."""
from pathlib import Path
import gzip
import io
import plistlib
import struct
import sys
import tarfile

ROOT = Path(__file__).resolve().parents[1]


def parse_ar(data: bytes):
    assert data.startswith(b"!<arch>\n"), "Not a Debian ar archive"
    pos = 8
    members = {}
    while pos < len(data):
        assert pos + 60 <= len(data), "Truncated ar header"
        hdr = data[pos:pos + 60]
        assert hdr[58:60] == b"`\n", "Bad ar header trailer"
        name = hdr[0:16].decode("ascii").strip().rstrip("/")
        size = int(hdr[48:58].decode("ascii").strip())
        pos += 60
        body = data[pos:pos + size]
        assert len(body) == size, f"Truncated member {name}"
        members[name] = body
        pos += size + (size % 2)
    return members


def verify_macho_bytes(blob: bytes, arch: str, label: str):
    assert len(blob) >= 32, f"{label}: too small"
    magic, cpu, sub = struct.unpack_from("<III", blob, 0)
    assert magic == 0xfeedfacf, f"{label}: expected thin 64-bit Mach-O, got {hex(magic)}"
    assert cpu == 0x100000c, f"{label}: expected CPU_TYPE_ARM64, got {hex(cpu)}"
    expected_sub = 0x80000002 if arch == "arm64e" else 0x0
    assert sub == expected_sub, f"{label}: expected subtype {hex(expected_sub)}, got {hex(sub)}"


def verify_deb(deb_path: Path, arch: str, check_macho: bool = True):
    raw = deb_path.read_bytes()
    members = parse_ar(raw)
    assert members.get("debian-binary") == b"2.0\n", "Bad debian-binary"
    assert "control.tar.gz" in members and "data.tar.gz" in members, "Missing tar members"

    ctl_map = {}
    with tarfile.open(fileobj=io.BytesIO(gzip.decompress(members["control.tar.gz"])), mode="r:") as tf:
        for m in tf.getmembers():
            if m.isfile():
                ctl_map[m.name.lstrip("./")] = tf.extractfile(m).read()
    assert "control" in ctl_map, "Missing control file"
    ctl_text = ctl_map["control"].decode("utf-8")
    assert "Package: com.ning.ios27controlcenter\n" in ctl_text
    assert "Name: iOS27控制中心\n" in ctl_text
    assert "Author: Ning\n" in ctl_text
    assert "Maintainer: Ning\n" in ctl_text
    assert f"Architecture: iphoneos-{arch}\n" in ctl_text
    assert "Depends: mobilesubstrate, preferenceloader\n" in ctl_text

    prefix = "var/jb/" if arch == "arm64" else ""
    files = {}
    with tarfile.open(fileobj=io.BytesIO(gzip.decompress(members["data.tar.gz"])), mode="r:") as tf:
        for m in tf.getmembers():
            assert m.uid == 0 and m.gid == 0, f"Non-root ownership on {m.name}"
            if m.isfile():
                rel = m.name.lstrip("./")
                if arch == "arm64":
                    assert rel.startswith("var/jb/"), f"arm64 rootless file outside var/jb/: {rel}"
                else:
                    assert not rel.startswith("var/jb/"), f"arm64e RootHide file must not start with var/jb/: {rel}"
                files[rel] = tf.extractfile(m).read()

    required = [
        prefix + "Library/MobileSubstrate/DynamicLibraries/CC27Backboard.dylib",
        prefix + "Library/MobileSubstrate/DynamicLibraries/CC27Backboard.plist",
        prefix + "Library/MobileSubstrate/DynamicLibraries/CC27SpringBoard.dylib",
        prefix + "Library/MobileSubstrate/DynamicLibraries/CC27SpringBoard.plist",
        prefix + "Library/PreferenceBundles/CC27Prefs.bundle/CC27Prefs",
        prefix + "Library/PreferenceBundles/CC27Prefs.bundle/Info.plist",
        prefix + "Library/PreferenceBundles/CC27Prefs.bundle/Root.plist",
        prefix + "Library/PreferenceLoader/Preferences/CC27PrefsEntry.plist",
        prefix + "Library/Application Support/iOS27ControlCenter/CC27Assets.bundle/Recipes/modulesBackgroundSheer.descendantrecipe",
        prefix + "Library/Application Support/iOS27ControlCenter/CC27Assets.bundle/Recipes/controlCenterFeatherBlur.materialrecipe",
        prefix + "Library/Application Support/iOS27ControlCenter/CC27Assets.bundle/Animations/Brightness.ca/main.caml",
    ]
    for req in required:
        assert req in files, f"Missing required payload file: {req}"

    # Validate XML plists inside package
    for plist_rel in [
        prefix + "Library/MobileSubstrate/DynamicLibraries/CC27Backboard.plist",
        prefix + "Library/MobileSubstrate/DynamicLibraries/CC27SpringBoard.plist",
        prefix + "Library/PreferenceBundles/CC27Prefs.bundle/Info.plist",
        prefix + "Library/PreferenceBundles/CC27Prefs.bundle/Root.plist",
        prefix + "Library/PreferenceLoader/Preferences/CC27PrefsEntry.plist",
    ]:
        parsed = plistlib.loads(files[plist_rel])
        assert isinstance(parsed, dict), f"Invalid plist dict: {plist_rel}"

    bb_filter = plistlib.loads(files[prefix + "Library/MobileSubstrate/DynamicLibraries/CC27Backboard.plist"])
    assert bb_filter["Filter"]["Bundles"] == ["com.apple.backboardd"]
    sb_filter = plistlib.loads(files[prefix + "Library/MobileSubstrate/DynamicLibraries/CC27SpringBoard.plist"])
    assert sb_filter["Filter"]["Bundles"] == ["com.apple.springboard"]

    if check_macho:
        for bin_rel in [
            prefix + "Library/MobileSubstrate/DynamicLibraries/CC27Backboard.dylib",
            prefix + "Library/MobileSubstrate/DynamicLibraries/CC27SpringBoard.dylib",
            prefix + "Library/PreferenceBundles/CC27Prefs.bundle/CC27Prefs",
        ]:
            verify_macho_bytes(files[bin_rel], arch, bin_rel)

    print(f"VERIFY_DEB_OK {deb_path.name} arch={arch} files={len(files)} size={len(raw)}")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("Usage: verify.py <deb_path> <arm64|arm64e>")
    verify_deb(Path(sys.argv[1]), sys.argv[2])
