#!/usr/bin/env python3
"""Offline checks for a future test package that replaces only the module repository.

With no arguments, validate fixture baselines and rejection of a renamed legacy
binary. With an actual deb and its independently source-built/signed dylib, also
validate the package. This script neither compiles nor generates an installable deb.
"""
import argparse
import hashlib
import plistlib
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tools'))
from package import BASELINES, archive, deb_members  # noqa: E402
from patch_macho_c27 import patch_text  # noqa: E402

SUFFIX = 'Library/MobileSubstrate/DynamicLibraries/'
LEGACY = 'ControlCenter18Modules'
CURRENT = 'ControlCenter27Modules'
FILTER = {'Filter': {'Bundles': ['com.apple.springboard', 'com.apple.Preferences']}}
MODULE_DIR = 'Library/ControlCenter27/Bundles/'


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def data_entries(raw):
    members = deb_members(raw)
    data = [v for k, v in members.items() if k.startswith('data.tar')]
    require(len(data) == 1, 'deb must have exactly one data archive')
    return archive(data[0])


def executable_code(blob):
    """Return architecture -> __TEXT,__text digest, ignoring names and signatures."""
    if blob.startswith(b'\xca\xfe\xba\xbe'):
        count, = struct.unpack_from('>I', blob, 4)
        require(1 <= count <= 2, 'unexpected fat slice count')
        parts = []
        for index in range(count):
            cpu, sub, off, size, _ = struct.unpack_from('>5I', blob, 8 + 20 * index)
            require(cpu == 0x0100000C and size and off + size <= len(blob), 'invalid ARM64 slice')
            part = blob[off:off + size]
            require(struct.unpack_from('<I', part, 8)[0] == sub, 'mismatched subtype')
            parts.append(part)
    else:
        parts = [blob]
    result = {}
    for part in parts:
        magic, cpu, subtype, kind, count, size = struct.unpack_from('<6I', part)
        require((magic, cpu, kind) == (0xFEEDFACF, 0x0100000C, 6), 'not an ARM64 dylib')
        pos, end = 32, 32 + size
        require(end <= len(part), 'truncated Mach-O commands')
        text = []
        for _ in range(count):
            require(pos + 8 <= end, 'truncated Mach-O command header')
            cmd, length = struct.unpack_from('<II', part, pos)
            require(length >= 8 and length % 8 == 0 and pos + length <= end, 'invalid Mach-O command size')
            if cmd == 0x19:  # LC_SEGMENT_64
                require(length >= 72, 'truncated segment')
                sections, = struct.unpack_from('<I', part, pos + 64)
                require(72 + 80 * sections <= length, 'truncated sections')
                for index in range(sections):
                    section = pos + 72 + 80 * index
                    name, segment, _, extent, offset = struct.unpack_from('<16s16sQQI', part, section)
                    if (name.rstrip(b'\0'), segment.rstrip(b'\0')) == (b'__text', b'__TEXT'):
                        require(0 < extent <= len(part) and offset + extent <= len(part), 'truncated executable code')
                        text.append(hashlib.sha256(part[offset:offset + extent]).hexdigest())
            pos += length
        require(pos == end and len(text) == 1 and subtype not in result, 'ambiguous executable code')
        result[subtype] = text[0]
    return result


def baseline(arch):
    prefix, digest = next((p, d) for a, p, d in BASELINES if a == arch)
    raw = (ROOT / f'Vendor/baseline-{arch}.deb').read_bytes()
    require(hashlib.sha256(raw).hexdigest() == digest, f'{arch}: baseline digest mismatch')
    entries = data_entries(raw)
    folder = prefix + SUFFIX
    require(plistlib.loads(entries[folder + LEGACY + '.plist'][1]) == FILTER, 'legacy injection filter changed')
    legacy = entries[folder + LEGACY + '.dylib'][1]
    manifests = {patch_text(p): patch_text(plistlib.loads(content)['CFBundleIdentifier'])
                 for p, (_, content) in entries.items()
                 if p.startswith(prefix + 'Library/ControlCenter18/Bundles/') and p.endswith('.bundle/Info.plist')}
    require(len(manifests) == 11, 'baseline no longer has 11 internal module manifests')
    return prefix, legacy, manifests


def verify(entries, arch, expected, legacy_set):
    prefix, _, manifests = baseline(arch)
    folder = prefix + SUFFIX
    name = folder + CURRENT + '.dylib'
    require(name in entries and entries[name][0].isfile() and entries[name][0].mode & 0o111,
            'missing regular executable replacement')
    actual = entries[name][1]
    require(actual == expected, 'payload does not match the supplied build output')
    code = executable_code(actual)
    architectures = {0, 0x80000002} if arch == 'arm64' else {0x80000002}
    require(code.keys() == architectures, 'incorrect architecture set')
    require(not legacy_set.intersection(code.values()), 'precompiled module code is still present')
    require(not any(Path(p).name.startswith(LEGACY) for p in entries), 'legacy module filename is still present')
    require([p for p in entries if Path(p).name == CURRENT + '.dylib'] == [name], 'duplicate module provider')
    require(plistlib.loads(entries[folder + CURRENT + '.plist'][1]) == FILTER, 'module filter changed')
    actual_manifests = {p: plistlib.loads(content)['CFBundleIdentifier'] for p, (_, content) in entries.items()
                        if p.startswith(prefix + MODULE_DIR) and p.endswith('.bundle/Info.plist')}
    require(actual_manifests == manifests, 'internal module registrations changed')
    return code


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--arch', choices=['arm64', 'arm64e'])
    parser.add_argument('--deb', type=Path)
    parser.add_argument('--dylib', type=Path)
    args = parser.parse_args()
    originals = {arch: baseline(arch)[1] for arch, *_ in BASELINES}
    legacy_set = {digest for blob in originals.values() for digest in executable_code(blob).values()}
    if args.arch is None and args.deb is None and args.dylib is None:
        from patch_macho_c27 import patch_macho_c27
        from prepare_core import iter_macho_slices
        for arch, original in originals.items():
            renamed, _ = patch_macho_c27(original)
            require(executable_code(renamed) == executable_code(original), f'{arch}: rename test invalid')
            require(all(legacy_set.intersection(executable_code(s).values()) for s in iter_macho_slices(renamed)),
                    f'{arch}: thinned legacy code escaped detection')
        print('MODULE_REPOSITORY_BASELINE_OK (two package trees; renamed and thinned legacy code detectable)')
        return
    if not all((args.arch, args.deb, args.dylib)):
        parser.error('--arch, --deb and --dylib must be given together')
    code = verify(data_entries(args.deb.read_bytes()), args.arch, args.dylib.read_bytes(), legacy_set)
    print('MODULE_REPOSITORY_PAYLOAD_OK', args.arch, code)


if __name__ == '__main__':
    main()
