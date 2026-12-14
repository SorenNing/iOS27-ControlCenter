#!/usr/bin/env python3
"""Offline archive tests; synthetic Mach-Os are never executed or shipped."""
import plistlib
import struct
import tarfile

from verify_repository import BASELINES, CURRENT, LEGACY, FILTER, SUFFIX, baseline, executable_code, verify
from patch_macho_c27 import patch_macho_c27
from prepare_core import iter_macho_slices


def synthetic_slice(subtype):
    start = 32 + 72 + 80
    data = b'module-repository verification fixture'
    header = struct.pack('<8I', 0xfeedfacf, 0x0100000c, subtype, 6, 1, 152, 0, 0)
    segment = struct.pack('<II16sQQQQIIII', 0x19, 152, b'__TEXT', 0, 4096, 0, start + len(data), 5, 5, 1, 0)
    section = struct.pack('<16s16sQQ8I', b'__text', b'__TEXT', start, len(data), start, 0, 0, 0, 0, 0, 0, 0)
    return header + segment + section + data


def synthetic_fat():
    first, second = synthetic_slice(0), synthetic_slice(0x80000002)
    header = struct.pack('>12I', 0xcafebabe, 2, 0x0100000c, 0, 0x4000, len(first), 14,
                         0x0100000c, 0x80000002, 0x8000, len(second), 14)
    return header.ljust(0x4000, b'\0') + first.ljust(0x4000, b'\0') + second


def entry(path, content, executable=False):
    info = tarfile.TarInfo(path)
    info.mode, info.size = (0o755 if executable else 0o644), len(content)
    return info, content


def rejects(reason, func):
    try:
        func()
    except ValueError as error:
        assert reason in str(error), (reason, str(error))
    else:
        raise AssertionError(f'accepted invalid candidate: {reason}')


def main():
    fixtures = {arch: baseline(arch) for arch, *_ in BASELINES}
    legacy = {d for _, blob, _ in fixtures.values() for d in executable_code(blob).values()}
    for arch, (prefix, original, manifests) in fixtures.items():
        folder = prefix + SUFFIX
        provider = folder + CURRENT + '.dylib'
        spec = folder + CURRENT + '.plist'
        old = folder + LEGACY + '.dylib'
        compiled = synthetic_fat() if arch == 'arm64' else synthetic_slice(0x80000002)
        data = {p: entry(p, plistlib.dumps({'CFBundleIdentifier': ident})) for p, ident in manifests.items()}
        data[provider], data[spec] = entry(provider, compiled, True), entry(spec, plistlib.dumps(FILTER))
        assert verify(data, arch, compiled, legacy)
        rejects('does not match', lambda: verify(data, arch, b'wrong build', legacy))
        rejects('legacy module filename', lambda: verify({**data, old: entry(old, original, True)}, arch, compiled, legacy))
        alias = 'alternate/' + CURRENT + '.dylib'
        rejects('duplicate module provider', lambda: verify({**data, alias: entry(alias, compiled, True)}, arch, compiled, legacy))
        rejects('filter changed', lambda: verify({**data, spec: entry(spec, plistlib.dumps({}))}, arch, compiled, legacy))
        trimmed = dict(data)
        del trimmed[next(iter(manifests))]
        rejects('registrations changed', lambda: verify(trimmed, arch, compiled, legacy))
        renamed, _ = patch_macho_c27(original)
        if arch == 'arm64e':
            renamed = next(s for s in iter_macho_slices(renamed) if 0x80000002 in executable_code(s))
        rejects('precompiled module code', lambda: verify({**data, provider: entry(provider, renamed, True)}, arch, renamed, legacy))
    print('MODULE_REPOSITORY_VERIFIER_OK 2 positive fixtures / 12 rejections')


if __name__ == '__main__':
    main()
