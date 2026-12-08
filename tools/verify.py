#!/usr/bin/env python3
"""Independent verifier for iOS27-ControlCenter 1.0.0 .deb packages (Zero-Glass, SpringBoard-only)."""
from pathlib import Path
import gzip
import io
import struct
import sys
import tarfile


def parse_ar(raw: bytes):
    assert raw.startswith(b"!<arch>\n"), "Not a valid ar archive"
    pos = 8
    members = {}
    while pos < len(raw):
        hdr = raw[pos:pos + 60]
        assert len(hdr) == 60 and hdr[58:60] == b"`\n", f"Corrupt ar header at {pos}"
        name = hdr[:16].decode("ascii").strip().rstrip("/")
        size = int(hdr[48:58].decode("ascii").strip())
        pos += 60
        data = raw[pos:pos + size]
        assert len(data) == size, f"Truncated member {name}"
        members[name] = data
        pos += size + (size % 2)
    return members


def verify_deb(deb_path: Path, arch: str, check_macho: bool = True):
    members = parse_ar(deb_path.read_bytes())
    assert members.get("debian-binary") == b"2.0\n", "Bad debian-binary"
    assert "control.tar.gz" in members and "data.tar.gz" in members

    with tarfile.open(fileobj=io.BytesIO(gzip.decompress(members["control.tar.gz"])), mode="r:") as ct:
        ctl_file = ct.extractfile("./control")
        assert ctl_file is not None, "Missing ./control"
        ctl = ctl_file.read().decode("utf-8")
        assert f"Architecture: iphoneos-{arch}" in ctl, ctl
        assert "Author: Ning" in ctl and "Maintainer: Ning" in ctl, ctl
        assert "Package: com.ning.ios27controlcenter" in ctl, ctl

    prefix = "./var/jb/" if arch == "arm64" else "./"
    required = {
        prefix + "Library/MobileSubstrate/DynamicLibraries/CC27SpringBoard.dylib",
        prefix + "Library/MobileSubstrate/DynamicLibraries/CC27SpringBoard.plist",
        prefix + "Library/PreferenceBundles/CC27Prefs.bundle/CC27Prefs",
        prefix + "Library/PreferenceBundles/CC27Prefs.bundle/Info.plist",
        prefix + "Library/PreferenceBundles/CC27Prefs.bundle/Root.plist",
        prefix + "Library/PreferenceLoader/Preferences/CC27PrefsEntry.plist",
        prefix + "usr/share/doc/com.ning.ios27controlcenter/README.md",
    }

    found_files = {}
    with tarfile.open(fileobj=io.BytesIO(gzip.decompress(members["data.tar.gz"])), mode="r:") as dt:
        for m in dt.getmembers():
            if m.isfile():
                assert "CC27Backboard" not in m.name, f"Unexpected backboardd file: {m.name}"
                if arch == "arm64":
                    assert m.name.startswith("./var/jb/"), f"Rootless path missing var/jb: {m.name}"
                else:
                    assert not m.name.startswith("./var/jb/"), f"RootHide path must not start with var/jb: {m.name}"
                found_files[m.name] = dt.extractfile(m).read()

    missing = required - set(found_files.keys())
    assert not missing, f"Missing required files: {missing}"

    icon_count = sum(1 for k in found_files if "CC27Assets.bundle/Icons/" in k)
    anim_count = sum(1 for k in found_files if "CC27Assets.bundle/Animations/" in k)
    assert icon_count >= 10, f"Too few bundled 27.3 icons: {icon_count}"
    assert anim_count >= 18, f"Too few bundled 27.3 animations: {anim_count}"

    if check_macho:
        expected_sub = 0x80000002 if arch == "arm64e" else 0
        for bin_rel in [
            prefix + "Library/MobileSubstrate/DynamicLibraries/CC27SpringBoard.dylib",
            prefix + "Library/PreferenceBundles/CC27Prefs.bundle/CC27Prefs",
        ]:
            raw = found_files[bin_rel]
            magic, cpu, sub = struct.unpack_from("<III", raw, 0)
            assert magic == 0xfeedfacf, (bin_rel, hex(magic))
            assert cpu == 0x100000c, (bin_rel, hex(cpu))
            assert sub == expected_sub, (bin_rel, hex(sub), hex(expected_sub))

    print(f"VERIFY_DEB_OK {deb_path.name} arch={arch} files={len(found_files)} icons={icon_count} anims={anim_count}")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("Usage: verify.py <deb> <arm64|arm64e>")
    verify_deb(Path(sys.argv[1]), sys.argv[2], check_macho=True)
